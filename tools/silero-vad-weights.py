"""Silero VAD（MIT、snakers4/silero-vad）の ONNX から、16kHz の重みだけを、エンジンが読む形（silero_vad_16k.bin）に書き出す。
tools/swift-deps.sh から呼ぶ。 使い方: python silero-vad-weights.py <silero_vad.onnx> <出力.bin>
形: 先頭 8 バイト "SVAD16K1"、続けて float32（リトルエンディアン）を下の順に。形は決まっているので書かない
"""
import sys

import numpy as np
import onnx
from onnx import numpy_helper

ORDER = [
    ("stft.forward_basis_buffer", (258, 1, 256)),
    ("encoder.0.reparam_conv.weight", (128, 129, 3)), ("encoder.0.reparam_conv.bias", (128,)),
    ("encoder.1.reparam_conv.weight", (64, 128, 3)), ("encoder.1.reparam_conv.bias", (64,)),
    ("encoder.2.reparam_conv.weight", (64, 64, 3)), ("encoder.2.reparam_conv.bias", (64,)),
    ("encoder.3.reparam_conv.weight", (128, 64, 3)), ("encoder.3.reparam_conv.bias", (128,)),
    ("decoder.rnn.weight_ih", (512, 128)), ("decoder.rnn.weight_hh", (512, 128)),
    ("decoder.rnn.bias_ih", (512,)), ("decoder.rnn.bias_hh", (512,)),
    ("decoder.decoder.2.weight", (1, 128, 1)), ("decoder.decoder.2.bias", (1,)),
]

model = onnx.load(sys.argv[1])
branch = next(a.g for a in model.graph.node[-1].attribute if a.name == "then_branch")
weights = {i.name.removeprefix("16k/"): numpy_helper.to_array(i) for i in branch.initializer}
with open(sys.argv[2], "wb") as out:
    out.write(b"SVAD16K1")
    for name, shape in ORDER:
        array = weights[name]
        assert array.shape == shape, (name, array.shape)
        out.write(np.ascontiguousarray(array, dtype="<f4").tobytes())
print(f"silero_vad_16k.bin: {sum(int(np.prod(s)) for _, s in ORDER)} 個の重み")
