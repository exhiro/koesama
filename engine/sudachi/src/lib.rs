//! Swift から Sudachi（sudachi.rs）を使うための C の窓口。
//! 設定は SudachiPy の `Dictionary(dict="full").tokenizer()` と同じ（sudachi.rs に同梱の sudachi.json、分割 C）。
//! 同梱の設定が使う部品（プラグイン）は、どれも sudachi.rs に組み込みのもの。外の部品（.dylib）は読まない。
use std::ffi::{c_char, CStr, CString};
use std::fmt::Write;
use std::path::PathBuf;
use std::sync::Arc;

use sudachi::analysis::stateful_tokenizer::StatefulTokenizer;
use sudachi::analysis::Mode;
use sudachi::config::Config;
use sudachi::dic::dictionary::JapaneseDictionary;
use sudachi::dic::subset::InfoSubset;
use sudachi::prelude::MorphemeList;

pub struct Handle {
    tokenizer: StatefulTokenizer<Arc<JapaneseDictionary>>,
    list: MorphemeList<Arc<JapaneseDictionary>>,
    dict: Arc<JapaneseDictionary>,
}

/// 辞書（system.dic）を開く。失敗したら null。
#[no_mangle]
pub unsafe extern "C" fn kd_sudachi_open(dictionary: *const c_char) -> *mut Handle {
    if dictionary.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(path) = CStr::from_ptr(dictionary).to_str() else { return std::ptr::null_mut() };
    let Ok(config) = Config::new(None, None, Some(PathBuf::from(path))) else { return std::ptr::null_mut() };
    // 外の部品を読まない: 設定の部品の名前が、すべて組み込みのもの（com.worksap.nlp.sudachi.）であること
    let plugins = config
        .input_text_plugins
        .iter()
        .chain(config.oov_provider_plugins.iter())
        .chain(config.path_rewrite_plugins.iter());
    for plugin in plugins {
        let name = plugin.get("class").and_then(|v| v.as_str()).unwrap_or("");
        if !name.starts_with("com.worksap.nlp.sudachi.") {
            return std::ptr::null_mut();
        }
    }
    let Ok(dict) = JapaneseDictionary::from_cfg(&config) else { return std::ptr::null_mut() };
    let dict = Arc::new(dict);
    let mut tokenizer = StatefulTokenizer::new(dict.clone(), Mode::C);
    tokenizer.set_subset(InfoSubset::all());
    let list = MorphemeList::empty(dict.clone());
    Box::into_raw(Box::new(Handle { tokenizer, list, dict }))
}

/// 文章を語に分ける。1語ごとに「始まり,終わり,品詞の番号,未知語なら1,読みのバイト数:読み」（始まりと終わりは UTF-8 のバイト位置）。
/// 返した文字列は kd_sudachi_free で放す。失敗したら null。
#[no_mangle]
pub unsafe extern "C" fn kd_sudachi_tokenize(handle: *mut Handle, text: *const c_char) -> *mut c_char {
    if handle.is_null() || text.is_null() {
        return std::ptr::null_mut();
    }
    let h = &mut *handle;
    let Ok(text) = CStr::from_ptr(text).to_str() else { return std::ptr::null_mut() };
    h.tokenizer.reset().push_str(text);
    if h.tokenizer.do_tokenize().is_err() || h.list.collect_results(&mut h.tokenizer).is_err() {
        return std::ptr::null_mut();
    }
    let mut out = String::new();
    for m in h.list.iter() {
        let reading = m.reading_form();
        let _ = write!(
            out,
            "{},{},{},{},{}:{}",
            m.begin(),
            m.end(),
            m.part_of_speech_id(),
            if m.is_oov() { 1 } else { 0 },
            reading.len(),
            reading
        );
    }
    CString::new(out).map(CString::into_raw).unwrap_or(std::ptr::null_mut())
}

/// 品詞の番号から、品詞（「名詞,普通名詞,一般,*,*,*」）。無ければ null。返した文字列は kd_sudachi_free で放す。
#[no_mangle]
pub unsafe extern "C" fn kd_sudachi_pos(handle: *mut Handle, id: u16) -> *mut c_char {
    if handle.is_null() {
        return std::ptr::null_mut();
    }
    let h = &*handle;
    match h.dict.grammar().pos_list.get(id as usize) {
        Some(pos) => CString::new(pos.join(",")).map(CString::into_raw).unwrap_or(std::ptr::null_mut()),
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn kd_sudachi_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

#[no_mangle]
pub unsafe extern "C" fn kd_sudachi_close(handle: *mut Handle) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}
