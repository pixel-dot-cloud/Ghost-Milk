import llama
import Foundation

// Probe 11: mtmd bitmap wrapper + bitmap pointer type
let bmpWrap = mtmd_helper_bitmap_init_from_file(nil as OpaquePointer?, "p", false, mtmd_helper_init_opt_default())
var probe11: Int = bmpWrap.bitmap

// Probe 12: chunks init existence + type
var probe12: Int = mtmd_input_chunks_init()

// Probe 13: tokenize bitmaps array param types
let bmps: [OpaquePointer?] = []
var probe13: Int = mtmd_tokenize(nil as OpaquePointer?, nil as OpaquePointer?, nil, bmps, 0)

// Probe 14: eval_chunks signature
var probe14: Int = mtmd_helper_eval_chunks(nil as OpaquePointer?, nil as OpaquePointer?, nil, 0, 0, 512, true, nil)

// Probe 15: mtmd_init_from_file
var probe15: Int = mtmd_init_from_file("p", nil as OpaquePointer?, mtmd_context_params_default())

// Probe 16: input_text struct init
var probe16: Int = mtmd_input_text(text: nil, text_len: 0, add_special: false, parse_special: true)

// Probe 17: helper_get_n_pos
var probe17: Int = mtmd_helper_get_n_pos(nil as OpaquePointer?)

// Probe 18: input_text text field type
var t = mtmd_input_text(text: nil, text_len: 0, add_special: false, parse_special: true)
var probe18: UInt = t.text_len

// Probe 19: from_parts
let parts: [UnsafePointer<mtmd_input_part>?] = []
var probe19: Int = mtmd_tokenize_from_parts(nil as OpaquePointer?, nil as OpaquePointer?, parts, 0, true)
