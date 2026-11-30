// supertools: what the agent visual tools share: the palette, the window setup,
// image loading, and the MCP server (see mcp/).
module supertools @link(env::DARWIN, "ImageIO.framework", "CoreGraphics.framework", "CoreFoundation.framework");

import milktea;
import milktea_gui;
import xray;
import glaze;
import std::io;
import std::io::file;
import std::core::dstring;
import std::os::env;
import stb_image;

extern fn char* supertools_load_image(ZString path, CInt* w, CInt* h);
extern fn void supertools_free(void* p);
extern fn double supertools_screen_height();
extern fn void supertools_center_window();
extern fn CInt stbi_write_png(ZString path, CInt w, CInt h, CInt comp, void* data, iptr stride);

// version is the release version, from the VERSION file at the repo root
// (the release workflow writes it before building).
fn String version() => ((String)$embed("../VERSION")).trim();

const int CELL_W = 8; // a hair over the font's advance at 17pt: letters sit at their natural spacing
const int CELL_H = 19;

// Palette
const uint BG_TOP     = 0x16181f;
const uint BG_BOTTOM  = 0x0c0d11;
const uint CARD       = 0x1c1f27;
const uint CARD_HOVER = 0x242833;
const uint EDGE       = 0x2c313d;
const uint ACCENT     = 0x5ab4ff;
const uint INK        = 0xeceef3;
const uint MUTED      = 0x8b92a3;
const uint FAINT      = 0x5a6070;

fn xray::Color rgb(uint hex) => xray::color_rgb((char)(hex >> 16), (char)(hex >> 8), (char)hex);
fn xray::Color rgba(uint hex, char a) => xray::color_rgba((char)(hex >> 16), (char)(hex >> 8), (char)hex, a);

fn xray::Decoration background() => xray::linear(rgb(BG_TOP), rgb(BG_BOTTOM));

// load_image decodes a file with ImageIO on macOS, and with stb_image for
// what ImageIO lacks (TGA, HDR, PNM, PIC) and on other systems.
fn xray::Image*? load_image(String path) {
	CInt w, h;
	char* px = supertools_load_image(path.zstr_tcopy(), &w, &h);
	if (px) {
		defer supertools_free(px);
		return xray::new_image(px[:(sz)w * h * 4], w, h);
	}
	int sw, sh, n;
	char* spx = stb_image::stbi_load(path.zstr_tcopy(), &sw, &sh, &n, 4);
	if (!spx) return io::FILE_NOT_VALID~;
	defer stb_image::stbi_image_free(spx);
	return xray::new_image(spx[:(sz)sw * sh * 4], sw, sh);
}

// Gif is every frame of an animated GIF, in one buffer of RGBA frames.
struct Gif {
	char[] frames;  // count * width * height * 4 bytes, straight alpha
	int[] delays;   // ms each frame stays up
	sz count;
	sz width;
	sz height;
}

// load_gif decodes every frame of a GIF file. Fails for other files, and
// for a GIF with a single frame, which load_image handles.
fn Gif? load_gif(String path) {
	char[] data = file::load_temp(path)!;
	if (data.len < 6 || (String)data[:3] != "GIF") return io::FILE_NOT_VALID~;
	int w, h, n, comp;
	int* delays;
	char* px = stb_image::stbi_load_gif_from_memory(data.ptr, (int)data.len, &delays, &w, &h, &n, &comp, 4);
	if (!px) return io::FILE_NOT_VALID~;
	defer stb_image::stbi_image_free(px);
	defer stb_image::stbi_image_free(delays);
	if (n < 2) return io::FILE_NOT_VALID~;
	sz total = (sz)n * w * h * 4;
	Gif g = { .count = n, .width = w, .height = h };
	g.frames = mem::new_array(char, total);
	g.frames[..] = px[:total];
	g.delays = mem::new_array(int, n);
	for (sz i = 0; i < n; i++) g.delays[i] = delays[i] < 20 ? 100 : delays[i]; // browsers treat 0-10ms as 100ms
	return g;
}

// json_str appends s as a JSON string literal.
fn void json_str(DString* out, String s) {
	out.append('"');
	foreach (c : s) {
		switch (c) {
			case '"': out.append("\\\"");
			case '\\': out.append("\\\\");
			case '\n': out.append("\\n");
			case '\r': out.append("\\r");
			case '\t': out.append("\\t");
			default:
				if (c < 0x20) {
					out.appendf("\\u%04x", c);
				} else {
					out.append(c);
				}
		}
	}
	out.append('"');
}

// write_png saves an image as a PNG file.
fn bool write_png(String path, xray::Image* img) {
	return stbi_write_png(
		path.zstr_tcopy(),
		(CInt)img.width,
		(CInt)img.height,
		4,
		img.rgba.ptr,
		(iptr)img.width * 4
	) != 0;
}

// placeholder is a flat tile for a file that would not decode.
fn xray::Image* placeholder() {
	char[4] grey = { 0x2a, 0x20, 0x30, 0xff };
	return xray::new_image(&grey, 1, 1);
}

// header is the window's top: an optional prompt, a hint line, and any
// buttons on the right. It doubles as the window's drag handle.
fn milktea::Node* header(String prompt, String hint, milktea::Node* right = null) {
	milktea::Node* text = milktea::vstack().window_drag().with_padding(1, 0, 1, 0);
	if (prompt.len > 0) {
		text.add(milktea::text(prompt, glaze::style().foreground(rgb(INK)).with_bold(true)));
	}
	text.add(milktea::text(hint, glaze::style().foreground(rgb(FAINT))));
	milktea::Node* top = milktea::hstack().with_align(xray::AlignItems.ALIGN_CENTER).add(text.fill(1));
	if (right) top.add(right);
	return top;
}

// button is a small rounded text button.
fn milktea::Node* button(String label, xray::ClickFn on_click, bool primary = false) {
	return milktea::text(label, glaze::style().foreground(rgb(primary ? 0x0c0d11 : INK)).with_bold(primary))
		.style(glaze::style()
			.background(rgb(primary ? ACCENT : CARD)), hover: glaze::style()
				.background(rgb(primary ? 0x7cc4ff : CARD_HOVER)))
		.decorate(xray::solid().round(8).padding(6, 14, 6, 14).with_border(1, rgb(primary ? ACCENT : EDGE)))
		.pointer(xray::PointerShape.HAND)
		.on_click(on_click);
}

// The loupe, a magnifying glass for zoom buttons: assets/loupe.png, rendered
// from assets/loupe.svg (rsvg-convert -w 48 -h 48), built into the binary.
const char[*] LOUPE_PNG = $embed("assets/loupe.png");
const sz LOUPE_SIZE = 16; // shown at, points
const sz LOUPE_BTN  = 30; // the round button around it, points
const sz LOUPE_GAP  = 8;  // between the button and the picture's corner, points

xray::Image* g_loupe @local;

fn xray::Image* loupe() @local {
	if (g_loupe) return g_loupe;
	int w, h, n;
	char* px = stb_image::stbi_load_from_memory(&LOUPE_PNG, LOUPE_PNG.len, &w, &h, &n, 4);
	if (!px) return g_loupe = placeholder();
	defer stb_image::stbi_image_free(px);
	return g_loupe = xray::new_image(px[:(sz)w * h * 4], w, h);
}

// zoom_corner is a round zoom button with the loupe on it, sitting in the
// bottom right corner of whatever it is stacked over: add it to a zstack
// after the picture. ref is what on_click gets as its id.
fn milktea::Node* zoom_corner(xray::ClickFn on_click, void* ref) {
	milktea::Node* btn = milktea::zstack()
		.width(xray::pixels(LOUPE_BTN))
		.height(xray::pixels(LOUPE_BTN))
		.style(glaze::style()
			.background(rgba(0x0c0d11, 170)), hover: glaze::style()
				.background(rgba(CARD_HOVER, 235)))
		.decorate(xray::solid().round((float)LOUPE_BTN / 2).with_border(1, rgba(INK, 60)))
		.add(xray::image(loupe(), CONTAIN)
			.width(xray::pixels(LOUPE_SIZE))
			.height(xray::pixels(LOUPE_SIZE))
			.center())
		.ref(ref)
		.pointer(xray::PointerShape.HAND)
		.on_click(on_click);
	return milktea::vstack()
		.add(milktea::hstack().add(btn).add(milktea::vstack().width(xray::pixels(LOUPE_GAP))))
		.add(milktea::vstack().height(xray::pixels(LOUPE_GAP)))
		.place(xray::JustifyContent.JUSTIFY_END, xray::AlignItems.ALIGN_END);
}

// FONT_FILES are where JetBrains Mono may be installed. It is drawn at its
// SemiBold weight; without it, Menlo Bold, which every Mac has. Both are
// asked for by name: CoreText swaps a name it does not know for a
// proportional font, so only a font known to be there is named.
const String[*] FONT_FILES = {
	"~/Library/Fonts/JetBrainsMono[wght].ttf",
	"~/Library/Fonts/JetBrainsMono-SemiBold.ttf",
	"/Library/Fonts/JetBrainsMono[wght].ttf",
	"/Library/Fonts/JetBrainsMono-SemiBold.ttf",
};

// use_font picks the tools' font, unless MILKTEA_FONT names one. Fonts are
// looked up by name only on macOS; elsewhere milktea's default stays.
fn void use_font() @local {
	if (!env::DARWIN) return;
	if (try want = env::tget_var("MILKTEA_FONT")) {
		if (want.len) return;
	}
	String font = "Menlo-Bold";
	String home = env::tget_var("HOME") ?? "";
	foreach (f : FONT_FILES) {
		String path = f.starts_with("~/") ? string::tformat("%s%s", home, f[1..]) : f;
		if (file::exists(path)) {
			font = "JetBrainsMono-SemiBold";
			break;
		}
	}
	milktea_gui::set_font(font, CELL_W, CELL_H, 17);
}

// center_window keeps the window in the middle of the screen while it opens:
// call it on every WINDOW_SIZE. The first second covers the window
// appearing and settling to its size; after that, where the user drags it
// is where it stays.
fn void center_window() {
	static sz until;
	sz now = milktea::time_ms();
	if (!until) until = now + 1000;
	if (now < until) supertools_center_window();
}

// window is the options every tool's window shares: borderless, rounded,
// dragged by its top row, and kept above other windows. Pass it to
// milktea_gui::run. With SUPERTOOLS_SCREENSHOT set, the first frame is written to
// that PNG instead.
fn milktea_gui::GuiOptions window(String title, int cols, int rows) {
	use_font();
	// Never taller than 80% of the screen: what does not fit shrinks or
	// scrolls.
	double screen_h = supertools_screen_height();
	if (screen_h > 0) {
		int max_rows = (int)(screen_h * 0.8 / CELL_H);
		if (rows > max_rows) rows = max_rows;
	}
	return {
		.screenshot_path = env::tget_var("SUPERTOOLS_SCREENSHOT") ?? "",
		.title = title,
		.cols = cols,
		.rows = rows,
		.cell_w = CELL_W,
		.cell_h = CELL_H,
		.font_size = 17,
		.chrome_rows = 1,
		.hide_window_buttons = true,
		.corner_radius = 12, // The agent is waiting on these: keep them above the terminal.
		.always_on_top = true,
	};
}

// Zoom is an image blown up over the whole window, fading in and out, with a
// Close button; the tool closes it on Esc too.
struct Zoom {
	xray::Image* img;
	milktea::Tween t;
}

const sz ZOOM_PAD = 24; // around the zoomed image, points

fn Zoom new_zoom() => { .t = milktea::tween(0, 160, EASE_OUT_CUBIC) };

fn void Zoom.open(&self, xray::Image* img) {
	self.img = img;
	self.t.update(1);
}

fn void Zoom.close(&self) => self.t.update(0);

// active is whether the zoom is open or opening: keys go to it, not the window.
fn bool Zoom.active(&self) => self.img && self.t.target != 0;

// layer is the zoom's overlay, for the top of a zstack, or null while it is
// closed. on_close is what its Close button calls.
fn milktea::Node* Zoom.layer(&self, xray::ClickFn on_close) {
	if (!self.img || !self.t.showing()) return null;
	return milktea::zstack().fill(1)
		.decorate(xray::solid(rgba(0x000000, 225)))
		.alpha(self.t.alpha())
		.block_pointer()
		.pointer(xray::PointerShape.ARROW)
		.add(milktea::hstack().fill(1)
			.add(milktea::vstack().width(xray::pixels(ZOOM_PAD)))
			.add(milktea::vstack().fill(1)
				.add(milktea::hstack().with_padding(1, 0, 1, 0)
					.add(milktea::vstack().fill(1).window_drag())
					.add(button("Close", on_close)))
				.add(xray::image(self.img, CONTAIN).fill(1))
				.add(milktea::vstack().height(xray::pixels(ZOOM_PAD))))
			.add(milktea::vstack().width(xray::pixels(ZOOM_PAD))));
}
