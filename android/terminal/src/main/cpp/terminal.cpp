#include <ghostty/vt.h>
#include <jni.h>
#include <algorithm>
#include <cstdint>
#include <memory>
#include <vector>

namespace {
struct Terminal {
  GhosttyTerminal vt = nullptr;
  GhosttyRenderState render = nullptr;
  GhosttyRenderStateRowIterator rows = nullptr;
  GhosttyRenderStateRowCells cells = nullptr;
  GhosttySearch search = nullptr;
  GhosttyKeyEncoder encoder = nullptr;
  GhosttyKeyEvent event = nullptr;
  uint16_t cols = 80, height = 24;
  bool reply_overflow = false;
  std::vector<uint8_t> replies;
  ~Terminal() {
    ghostty_search_free(search);
    ghostty_key_event_free(event);
    ghostty_key_encoder_free(encoder);
    ghostty_render_state_row_cells_free(cells);
    ghostty_render_state_row_iterator_free(rows);
    ghostty_render_state_free(render);
    ghostty_terminal_free(vt);
  }
};
void fail(JNIEnv* env, const char* message) {
  env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), message);
}
Terminal* get(jlong value) {
  return reinterpret_cast<Terminal*>(value);
}
jbyteArray bytes(JNIEnv* env, const std::vector<uint8_t>& data) {
  auto out = env->NewByteArray(static_cast<jsize>(data.size()));
  if (out && !data.empty())
    env->SetByteArrayRegion(out, 0, static_cast<jsize>(data.size()),
                            reinterpret_cast<const jbyte*>(data.data()));
  return out;
}
void reply(GhosttyTerminal, void* context, const uint8_t* data, size_t len) {
  auto* t = static_cast<Terminal*>(context);
  if (t->replies.size() + len <= 1024 * 1024)
    t->replies.insert(t->replies.end(), data, data + len);
  else
    t->reply_overflow = true;
}
void integer(std::vector<uint8_t>& out, uint32_t n) {
  for (int i = 0; i < 4; i++)
    out.push_back((n >> (i * 8)) & 255);
}
uint32_t color(GhosttyColorRgb c) {
  return 0xff000000u | (c.r << 16) | (c.g << 8) | c.b;
}
GhosttyKey key(jint k) {
  switch (k) {
    case 1:
      return GHOSTTY_KEY_ENTER;
    case 2:
      return GHOSTTY_KEY_BACKSPACE;
    case 3:
      return GHOSTTY_KEY_TAB;
    case 4:
      return GHOSTTY_KEY_ESCAPE;
    case 5:
      return GHOSTTY_KEY_ARROW_UP;
    case 6:
      return GHOSTTY_KEY_ARROW_DOWN;
    case 7:
      return GHOSTTY_KEY_ARROW_LEFT;
    case 8:
      return GHOSTTY_KEY_ARROW_RIGHT;
    case 9:
      return GHOSTTY_KEY_DELETE;
    case 10:
      return GHOSTTY_KEY_HOME;
    case 11:
      return GHOSTTY_KEY_END;
    case 12:
      return GHOSTTY_KEY_PAGE_UP;
    case 13:
      return GHOSTTY_KEY_PAGE_DOWN;
    case 14:
      return GHOSTTY_KEY_INSERT;
    case 15:
      return GHOSTTY_KEY_F1;
    case 16:
      return GHOSTTY_KEY_F2;
    case 17:
      return GHOSTTY_KEY_F3;
    case 18:
      return GHOSTTY_KEY_F4;
    case 19:
      return GHOSTTY_KEY_F5;
    case 20:
      return GHOSTTY_KEY_F6;
    case 21:
      return GHOSTTY_KEY_F7;
    case 22:
      return GHOSTTY_KEY_F8;
    case 23:
      return GHOSTTY_KEY_F9;
    case 24:
      return GHOSTTY_KEY_F10;
    case 25:
      return GHOSTTY_KEY_F11;
    case 26:
      return GHOSTTY_KEY_F12;
    default:
      return GHOSTTY_KEY_UNIDENTIFIED;
  }
}
}  // namespace
extern "C" JNIEXPORT jlong JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_create(JNIEnv* env,
                                                    jobject,
                                                    jint cols,
                                                    jint rows) {
  auto t = std::make_unique<Terminal>();
  t->cols = std::clamp(cols, 2, 512);
  t->height = std::clamp(rows, 1, 256);
  if (ghostty_terminal_new(nullptr, &t->vt, t->cols, t->height) !=
          GHOSTTY_SUCCESS ||
      ghostty_render_state_new(nullptr, &t->render) != GHOSTTY_SUCCESS ||
      ghostty_render_state_row_iterator_new(nullptr, &t->rows) !=
          GHOSTTY_SUCCESS ||
      ghostty_render_state_row_cells_new(nullptr, &t->cells) !=
          GHOSTTY_SUCCESS ||
      ghostty_key_encoder_new(nullptr, &t->encoder) != GHOSTTY_SUCCESS ||
      ghostty_key_event_new(nullptr, &t->event) != GHOSTTY_SUCCESS) {
    fail(env, "Terminal allocation failed");
    return 0;
  }
  const size_t history_bytes = 16 * 1024 * 1024, history_lines = 10000;
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES,
                       &history_bytes);
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES,
                       &history_lines);
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_USERDATA, t.get());
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_WRITE_PTY,
                       reinterpret_cast<const void*>(reply));
  return reinterpret_cast<jlong>(t.release());
}
extern "C" JNIEXPORT void JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_destroy(JNIEnv*,
                                                     jobject,
                                                     jlong ptr) {
  delete get(ptr);
}
extern "C" JNIEXPORT jbyteArray JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_feed(JNIEnv* env,
                                                  jobject,
                                                  jlong ptr,
                                                  jbyteArray input) {
  auto* t = get(ptr);
  auto count = env->GetArrayLength(input);
  std::vector<uint8_t> data(count);
  if (count > 0)
    env->GetByteArrayRegion(input, 0, count,
                            reinterpret_cast<jbyte*>(data.data()));
  t->replies.clear();
  t->reply_overflow = false;
  ghostty_terminal_vt_write(t->vt, data.data(), data.size());
  if (t->reply_overflow) {
    fail(env, "Terminal response limit exceeded");
    return nullptr;
  }
  return bytes(env, t->replies);
}
extern "C" JNIEXPORT void JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_resize(JNIEnv*,
                                                    jobject,
                                                    jlong ptr,
                                                    jint cols,
                                                    jint rows) {
  auto* t = get(ptr);
  t->cols = std::clamp(cols, 2, 512);
  t->height = std::clamp(rows, 1, 256);
  ghostty_terminal_resize(t->vt, t->cols, t->height, 0, 0);
}
extern "C" JNIEXPORT void JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_scroll(JNIEnv*,
                                                    jobject,
                                                    jlong ptr,
                                                    jint delta) {
  GhosttyTerminalScrollViewport behavior = {};
  behavior.tag = GHOSTTY_SCROLL_VIEWPORT_DELTA;
  behavior.value.delta = delta;
  ghostty_terminal_scroll_viewport(get(ptr)->vt, behavior);
}
extern "C" JNIEXPORT jbyteArray JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_encodeKey(JNIEnv* env,
                                                       jobject,
                                                       jlong ptr,
                                                       jint code,
                                                       jint mods) {
  auto* t = get(ptr);
  ghostty_key_encoder_setopt_from_terminal(t->encoder, t->vt);
  ghostty_key_event_set_action(t->event, GHOSTTY_KEY_ACTION_PRESS);
  ghostty_key_event_set_key(t->event, key(code));
  ghostty_key_event_set_mods(t->event, static_cast<GhosttyMods>(mods));
  char buffer[256];
  size_t written = 0;
  if (ghostty_key_encoder_encode(t->encoder, t->event, buffer, sizeof(buffer),
                                 &written) != GHOSTTY_SUCCESS)
    return bytes(env, {});
  return bytes(env, std::vector<uint8_t>(buffer, buffer + written));
}
extern "C" JNIEXPORT jbyteArray JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_frame(JNIEnv* env,
                                                   jobject,
                                                   jlong ptr) {
  auto* t = get(ptr);
  if (ghostty_render_state_update(t->render, t->vt) != GHOSTTY_SUCCESS) {
    fail(env, "Terminal frame failed");
    return nullptr;
  }
  GhosttyRenderStateColors colors =
      GHOSTTY_INIT_SIZED(GhosttyRenderStateColors);
  GhosttyRenderStateCursor cursor =
      GHOSTTY_INIT_SIZED(GhosttyRenderStateCursor);
  ghostty_render_state_get(t->render, GHOSTTY_RENDER_STATE_DATA_COLORS,
                           &colors);
  ghostty_render_state_get(t->render, GHOSTTY_RENDER_STATE_DATA_CURSOR,
                           &cursor);
  std::vector<uint8_t> out;
  out.reserve(t->cols * t->height * 24);
  integer(out, t->cols);
  integer(out, t->height);
  integer(out, cursor.viewport_has_value ? cursor.viewport_x : 0);
  integer(out, cursor.viewport_has_value ? cursor.viewport_y : 0);
  integer(out, cursor.visible && cursor.viewport_has_value);
  integer(out, color(colors.background));
  integer(out, color(colors.foreground));
  integer(out, static_cast<uint32_t>(cursor.visual_style));
  integer(out, cursor.blinking);
  integer(out,
          color(colors.cursor_has_value ? colors.cursor : colors.foreground));
  ghostty_render_state_get(t->render, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR,
                           &t->rows);
  uint32_t y = 0;
  while (ghostty_render_state_row_iterator_next(t->rows)) {
    ghostty_render_state_row_get(t->rows, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS,
                                 &t->cells);
    uint32_t x = 0;
    while (ghostty_render_state_row_cells_next(t->cells)) {
      GhosttyStyle style = GHOSTTY_INIT_SIZED(GhosttyStyle);
      ghostty_render_state_row_cells_get(
          t->cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style);
      GhosttyColorRgb fg = colors.foreground, bg = colors.background;
      ghostty_render_state_row_cells_get(
          t->cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg);
      ghostty_render_state_row_cells_get(
          t->cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg);
      if (style.inverse)
        std::swap(fg, bg);
      bool selected = false;
      ghostty_render_state_row_cells_get(
          t->cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED, &selected);
      if (selected) {
        fg = {255, 255, 255};
        bg = {0, 97, 203};
      }
      GhosttyBuffer text = {nullptr, 0, 0};
      ghostty_render_state_row_cells_get(
          t->cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &text);
      if (text.len > 65536) {
        fail(env, "Oversized terminal grapheme");
        return nullptr;
      }
      std::vector<uint8_t> utf8(text.len);
      text.ptr = utf8.data();
      text.cap = utf8.size();
      ghostty_render_state_row_cells_get(
          t->cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &text);
      integer(out, x++);
      integer(out, y);
      integer(out, color(fg));
      integer(out, color(bg));
      integer(out, (style.bold ? 1 : 0) | (style.italic ? 2 : 0) |
                       (style.underline ? 4 : 0) | (style.invisible ? 8 : 0) |
                       (style.strikethrough ? 16 : 0));
      integer(out, static_cast<uint32_t>(text.len));
      if (out.size() + utf8.size() > 32 * 1024 * 1024) {
        fail(env, "Terminal frame limit exceeded");
        return nullptr;
      }
      out.insert(out.end(), utf8.begin(), utf8.end());
    }
    y++;
  }
  ghostty_render_state_clean(t->render);
  return bytes(env, out);
}
extern "C" JNIEXPORT jbyteArray JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_text(JNIEnv* env,
                                                  jobject,
                                                  jlong ptr) {
  GhosttyFormatter f = nullptr;
  GhosttyFormatterTerminalOptions options =
      GHOSTTY_INIT_SIZED(GhosttyFormatterTerminalOptions);
  options.trim = true;
  options.unwrap = true;
  if (ghostty_formatter_terminal_new(nullptr, &f, get(ptr)->vt, options) !=
      GHOSTTY_SUCCESS)
    return bytes(env, {});
  size_t count = 0;
  ghostty_formatter_format_buf(f, nullptr, 0, &count);
  std::vector<uint8_t> data(count);
  ghostty_formatter_format_buf(f, data.data(), data.size(), &count);
  ghostty_formatter_free(f);
  return bytes(env, data);
}
extern "C" JNIEXPORT jbyteArray JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_paste(JNIEnv* env,
                                                   jobject,
                                                   jlong ptr,
                                                   jbyteArray input,
                                                   jboolean confirmed) {
  auto* t = get(ptr);
  auto count = env->GetArrayLength(input);
  if (count == 0)
    return bytes(env, {});
  if (count > 1024 * 1024) {
    fail(env, "Paste exceeds 1 MiB");
    return nullptr;
  }
  std::vector<char> data(count);
  env->GetByteArrayRegion(input, 0, count,
                          reinterpret_cast<jbyte*>(data.data()));
  if (!confirmed && !ghostty_paste_is_safe(data.data(), data.size())) {
    fail(env, "Paste requires confirmation");
    return nullptr;
  }
  GhosttyTerminalModeConfig mode = {GHOSTTY_MODE_BRACKETED_PASTE, false};
  ghostty_terminal_get(t->vt, GHOSTTY_TERMINAL_DATA_MODE, &mode);
  size_t size = 0;
  ghostty_paste_encode(data.data(), data.size(), mode.value, nullptr, 0, &size);
  std::vector<uint8_t> out(size);
  ghostty_paste_encode(data.data(), data.size(), mode.value,
                       reinterpret_cast<char*>(out.data()), out.size(), &size);
  return bytes(env, out);
}
extern "C" JNIEXPORT jintArray JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_find(JNIEnv* env,
                                                  jobject,
                                                  jlong ptr,
                                                  jbyteArray query,
                                                  jint direction) {
  auto* t = get(ptr);
  const auto length = env->GetArrayLength(query);
  if (length > 1024) {
    fail(env, "Search query too long");
    return nullptr;
  }
  std::vector<uint8_t> text(length);
  if (length > 0)
    env->GetByteArrayRegion(query, 0, length,
                            reinterpret_cast<jbyte*>(text.data()));
  if (!t->search &&
      ghostty_search_new(nullptr, &t->search, t->vt) != GHOSTTY_SUCCESS) {
    fail(env, "Search allocation failed");
    return nullptr;
  }
  GhosttyString needle = {text.data(), text.size()};
  ghostty_search_set(t->search, GHOSTTY_SEARCH_OPT_NEEDLE, &needle);
  size_t total = 0, index = 0;
  if (length > 0) {
    if (ghostty_search_run(t->search) != GHOSTTY_SUCCESS) {
      fail(env, "Search failed");
      return nullptr;
    }
    ghostty_search_get(t->search, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &total);
    if (total > 0) {
      ghostty_search_set(t->search,
                         direction < 0 ? GHOSTTY_SEARCH_OPT_SELECT_PREV
                                       : GHOSTTY_SEARCH_OPT_SELECT_NEXT,
                         nullptr);
      ghostty_search_get(t->search, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index);
      GhosttySelection selection = GHOSTTY_INIT_SIZED(GhosttySelection);
      if (ghostty_search_get(t->search, GHOSTTY_SEARCH_DATA_SELECTED_MATCH,
                             &selection) == GHOSTTY_SUCCESS)
        ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_SELECTION, &selection);
    }
  }
  if (total == 0)
    ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_SELECTION, nullptr);
  const jint counts[2] = {total > 0 ? static_cast<jint>(index + 1) : 0,
                          static_cast<jint>(total)};
  auto out = env->NewIntArray(2);
  env->SetIntArrayRegion(out, 0, 2, counts);
  return out;
}
extern "C" JNIEXPORT void JNICALL
Java_io_mamahuhu_ion_terminal_NativeTerminal_appearance(JNIEnv*,
                                                        jobject,
                                                        jlong ptr,
                                                        jint palette,
                                                        jint style,
                                                        jboolean blink) {
  auto* t = get(ptr);
  GhosttyColorRgb fg = {230, 230, 230}, bg = {21, 21, 21}, cursor = fg;
  if (palette == 1) {
    fg = {32, 32, 32};
    bg = {246, 246, 246};
    cursor = fg;
  }
  if (palette == 2) {
    fg = {219, 234, 254};
    bg = {11, 18, 32};
    cursor = {147, 197, 253};
  }
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &fg);
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &bg);
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor);
  const auto cursor_style = static_cast<GhosttyTerminalCursorStyle>(style);
  const bool blinking = blink;
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE,
                       &cursor_style);
  ghostty_terminal_set(t->vt, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK,
                       &blinking);
  const uint8_t reset_cursor[] = {27, '[', '0', ' ', 'q'};
  ghostty_terminal_vt_write(t->vt, reset_cursor, sizeof(reset_cursor));
}
