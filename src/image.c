// supertools_load_image decodes an image file with ImageIO into straight-alpha RGBA8 at its own
// size. Returns a malloc'd buffer (free with supertools_free) or NULL. Elsewhere there is no
// ImageIO and it always returns NULL, leaving every file to stb_image (see load_image).
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#include <ImageIO/ImageIO.h>
#include <CoreGraphics/CoreGraphics.h>

unsigned char *supertools_load_image(const char *path, int *out_w, int *out_h) {
	CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), false);
	if (!url) return NULL;
	CGImageSourceRef src = CGImageSourceCreateWithURL(url, NULL);
	CFRelease(url);
	if (!src) return NULL;
	CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, NULL);
	CFRelease(src);
	if (!img) return NULL;
	int w = (int)CGImageGetWidth(img), h = (int)CGImageGetHeight(img);
	unsigned char *px = calloc((size_t)w * h, 4);
	CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
	CGContextRef ctx = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGColorSpaceRelease(cs);
	if (!ctx) { CGImageRelease(img); free(px); return NULL; }
	CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
	CGContextRelease(ctx);
	CGImageRelease(img);
	// Un-premultiply: xray images carry straight alpha.
	for (size_t i = 0; i < (size_t)w * h; i++) {
		unsigned char *p = px + i * 4;
		if (p[3] && p[3] < 255) for (int c = 0; c < 3; c++) p[c] = (unsigned char)(p[c] * 255 / p[3]);
	}
	*out_w = w;
	*out_h = h;
	return px;
}
#else
unsigned char *supertools_load_image(const char *path, int *out_w, int *out_h) {
	(void)path;
	(void)out_w;
	(void)out_h;
	return NULL;
}
#endif

void supertools_free(void *p) { free(p); }

// supertools_screen_height is the main display's height in points, or 0
// where it is not known (off macOS).
// supertools_center_window puts the app's window in the middle of the
// visible part of its screen (below the menu bar, above the Dock). AppKit's
// own -center sits a window a third of the way down instead.
#if defined(__APPLE__)
#include <objc/runtime.h>
#include <objc/message.h>

double supertools_screen_height(void) {
	return CGDisplayBounds(CGMainDisplayID()).size.height;
}

static id msg(id obj, const char *sel) {
	return ((id (*)(id, SEL))objc_msgSend)(obj, sel_registerName(sel));
}

static CGRect rect_msg(id obj, const char *sel) {
#if defined(__x86_64__)
	CGRect r;
	((void (*)(CGRect *, id, SEL))objc_msgSend_stret)(&r, obj, sel_registerName(sel));
	return r;
#else
	return ((CGRect (*)(id, SEL))objc_msgSend)(obj, sel_registerName(sel));
#endif
}

void supertools_center_window(void) {
	id app = msg((id)objc_getClass("NSApplication"), "sharedApplication");
	id win = app ? msg(msg(app, "windows"), "firstObject") : NULL;
	if (!win) return;
	id screen = msg(win, "screen");
	if (!screen) screen = msg((id)objc_getClass("NSScreen"), "mainScreen");
	if (!screen) return;
	CGRect frame = rect_msg(win, "frame");
	CGRect vis   = rect_msg(screen, "visibleFrame");
	CGPoint origin = {
		vis.origin.x + (vis.size.width - frame.size.width) / 2,
		vis.origin.y + (vis.size.height - frame.size.height) / 2,
	};
	((void (*)(id, SEL, CGPoint))objc_msgSend)(win, sel_registerName("setFrameOrigin:"), origin);
}
#else
double supertools_screen_height(void) { return 0; }
void supertools_center_window(void) {}
#endif
