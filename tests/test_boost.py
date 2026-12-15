import math

import numpy as np
import pytest

from haas2me._vendor.vocabulary import Vocabulary
from haas2me.boost import BoostTree, guarded, has_speech


def test_scores_along_a_word_and_retraction():
    tree = BoostTree([[5, 6, 7]], vocab_size=10)
    s1 = math.log(2) + 1
    s2 = math.log(3) + 1
    score, a = tree.advance(0, 5)
    assert score == pytest.approx(1.0)
    score, b = tree.advance(a, 6)
    assert score == pytest.approx(s1)
    # 途中で外れると、それまでの加点を取り消す
    score, state = tree.advance(b, 9)
    assert score == pytest.approx(-(1.0 + s1)) and state == 0
    # 言い切った後は取り消さない
    score, end = tree.advance(b, 7)
    assert score == pytest.approx(s2)
    assert tree.advance(end, 9) == (0.0, 0)


def test_scores_vector_matches_advance():
    tree = BoostTree([[1, 2, 3], [2, 3, 4], [2, 5], [1]], vocab_size=8)
    for state in range(len(tree.children)):
        vec = tree.scores(state)
        for token in range(8):
            assert vec[token] == pytest.approx(tree.advance(state, token)[0])


def test_fail_link_keeps_suffix_match():
    # 1 2 の後に 3 4 が来たら、2 3 4 の途中として扱う
    tree = BoostTree([[1, 2, 9], [2, 3, 4]], vocab_size=10)
    _, s = tree.advance(0, 1)
    _, s = tree.advance(s, 2)
    score, s = tree.advance(s, 3)
    # 1 2 の加点（1 + 1+ln2）を取り消して 2 の分（1）に戻し、3 の分を足す
    assert score == pytest.approx(-(1 + 1 + math.log(2)) + 1 + (1 + math.log(2)))
    assert tree.advance(s, 4)[0] == pytest.approx(1 + math.log(3))


def test_empty_tree_is_falsy():
    assert not BoostTree([], vocab_size=4)


def test_has_speech():
    assert not has_speech(np.zeros(16000, dtype=np.float32))
    assert has_speech(np.full(16000, 0.1, dtype=np.float32))


def test_guarded_keeps_only_changes_with_a_whole_word():
    v = Vocabulary({"Haas": ["ハース"]})
    assert guarded("今日はハウスを使う", "今日はハースを使う", v) == "今日はハースを使う"
    assert guarded("今日は晴れです", "今日はハレです", v) == "今日は晴れです"
