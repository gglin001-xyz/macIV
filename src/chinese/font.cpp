// Native font support for GTA IV 1.0.8.0. The resource builder assigns each
// non-Latin character a cell in font_chs, starting at guest character 0x4000.
#include "hook_util.h"
#include "runtime/x87.h"
#include <cstdio>

namespace recomp::gen {
using namespace hook;
void f_00884110_lifted(Ctx&);
void f_00874040_lifted(Ctx&);
void f_008843E0_lifted(Ctx&);
void f_008859E0_lifted(Ctx&);
void f_0088A690_lifted(Ctx&);

namespace {
constexpr uint32_t first = 0x4000, cells = 4096;
constexpr uint32_t render = 0xF38114, resolution = 0xF3814C, fonts = 0x11EC930;
uint32_t atlas;
bool chinese(uint16_t ch) { return ch >= first && ch < first + cells; }
bool glyph(uint16_t index) { return chinese(uint16_t(index + 0x20)); }
bool token(uint16_t ch) { return ch == '~' || ch == 0x807e; }
bool closing(uint16_t ch) { return ch >= first && ch < first + 16; }

void load_atlas(Ctx& c) {
    c.ecx = c.esi;
    Ctx lookup = c;
    atlas = CallGuest(lookup, 0x43A490, {0xe055bca6}); // font_chs in this font dictionary
    if (atlas) std::fprintf(stderr, "Chinese font atlas loaded\n");
}

float advance(uint32_t font, int extra, float edge, float scale) {
    const float spacing = extra < 0 ? 0 : RdF32(fonts + font * 0x258 + 0x204 + 4 * extra);
    return ((31.f + spacing) / RdF32(resolution) + edge) * scale;
}

// Read one western word or one ideograph (including its closing punctuation).
uint32_t word_end(uint32_t start) {
    uint32_t p = start;
    for (uint16_t ch; (ch = Rd16(p)) != 0 && ch != ' ' && !token(ch); p += 2) {
        if (chinese(ch)) {
            if (p == start) p += 2;
            break;
        }
    }
    // Asset generation reserves the first 16 cells for trailing punctuation.
    while (closing(Rd16(p))) p += 2;
    // Keep the last two ideographs together if only one would be left on
    // the final line, including before an explicit game line break.
    if (chinese(Rd16(start)) && chinese(Rd16(p))) {
        uint32_t tail = p + 2;
        while (closing(Rd16(tail))) tail += 2;
        if (!Rd16(tail) || (token(Rd16(tail)) && Rd16(tail+2) == 'n' && token(Rd16(tail+4))))
            p = tail;
    }
    return p;
}

// The layout loop parses one leading token before passing its new cursor
// to SkipWord. Both the measurement and the longest-word scan need that span.
uint32_t after_leading_token(uint32_t start) {
    if (!token(Rd16(start))) return start;
    uint32_t p = start + 2;
    while (Rd16(p) && !token(Rd16(p))) p += 2;
    return Rd16(p) ? p + 2 : start;
}
}

void hook_00887640(Ctx& c) { load_atlas(c); }
void hook_00887CB4(Ctx& c) { load_atlas(c); }

void f_00884110(Ctx& c) {
    if (!atlas || !glyph(Rd16(c.esp + 4))) return f_00884110_lifted(c);
    Ctx lookup = c;
    uint32_t details = 0x11F5BC8 + 0x48 * (CallGuest(lookup, 0x8840B0, {}) & 0xff);
    x87::LoadF32(c.fpu, Bits(advance(Rd8(details+0x28), Rd8(details+0x29),
                                      RdF32(details+0x34), RdF32(details+4))));
    c.esp += 4;
}

void f_00874040(Ctx& c) {
    if (!atlas || !glyph(Rd16(c.esp + 4))) return f_00874040_lifted(c);
    const int extra = Rd8(c.esp+8) ? Rd8(render+0x25) : -1;
    x87::LoadF32(c.fpu, Bits(advance(Rd8(render+0x29), extra, RdF32(render+0x2c), RdF32(render+0xc))));
    c.esp += 4;
}

void f_008843E0(Ctx& c) {
    const uint16_t ch = uint16_t(Rd16(c.esp+12) + 0x20);
    if (!atlas || !chinese(ch) || Rd32(render+0x30)) return f_008843E0_lifted(c);
    const float x = RdF32(c.esp+4), y = RdF32(c.esp+8);
    const float w = advance(Rd8(render+0x29), -1, RdF32(render+0x2c), RdF32(render+0xc));
    const float h = RdF32(render+0x10) * .06558f;
    if (x+w >= 0 && x < 1 && y+h >= 0 && y < 1) {
        Ctx draw = c;
        draw.esp -= 32;
        const uint32_t screen = draw.esp, uv = screen + 16;
        const unsigned cell = ch - first;
        float left = (cell % 64) / 64.f, top = (cell / 64) / 64.f;
        const float rect[] = {x, y+h*.95f, x+w, y+h*.065f,
                              left, top+1.f/64, left+1.f/64, top};
        for (int i=0; i<8; ++i) WrF32(screen + 4*i, rect[i]);
        CallGuest(draw, 0x85CF60, {atlas, 1});
        CallGuest(draw, 0x884300, {screen, uv, Rd32(render+0x18), 0});
        const uint32_t original = Rd32(fonts + 0x258*Rd8(render+0x29) + 0x240);
        if (original) CallGuest(draw, 0x85CF60, {original, 1});
    }
    c.esp += 4;
}

void f_008859E0(Ctx& c) {
    const uint32_t p = Rd32(c.esp+4);
    if (!atlas || !p) return f_008859E0_lifted(c);
    if (Rd32(c.esp) == 0x88B2FD) {
        // The longest-word loop advances another character past its return
        // value. Only spaces are separators that it should discard.
        const uint32_t end = word_end(after_leading_token(p));
        c.eax = end > p && Rd16(end) && Rd16(end) != ' ' ? end-2 : end;
    } else {
        c.eax = word_end(p);
    }
    c.esp += 4;
}

void f_0088A690(Ctx& c) {
    const uint32_t start = Rd32(c.esp+4);
    if (!atlas || !start || Rd8(c.esp+8)) return f_0088A690_lifted(c);
    // Only the wrapping loop and longest-word scan ask for a break unit.
    // Other callers use the original width for sizing their UI.
    const uint32_t caller = Rd32(c.esp);
    if (caller != 0x88B584 && caller != 0x88B2D8) return f_0088A690_lifted(c);
    const uint32_t after_token = after_leading_token(start);
    const uint32_t end = word_end(after_token);
    if (end == start || (!chinese(Rd16(after_token)) && !chinese(Rd16(end))
        && !closing(Rd16(end-2))))
        return f_0088A690_lifted(c);
    // Feed the stock width routine a terminated word on this thread's own
    // guest stack. It retains the active font, scale, and native token rules.
    const uint32_t bytes = end-start;
    const uint32_t saved = c.esp;
    c.esp -= ((bytes+2+15)&~15u) + 16;
    const uint32_t copy = c.esp+16;
    std::memcpy(GPtr(copy), GPtr(start), bytes);
    Wr16(copy+bytes, 0);
    Wr32(c.esp, Rd32(saved));
    Wr32(c.esp+4, copy);
    Wr32(c.esp+8, 1);
    f_0088A690_lifted(c);
    c.esp = saved+4;
}
}
