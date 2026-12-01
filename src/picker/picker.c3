// picker: a blocking chooser for agents. Shows a grid of options (text,
// images, or cards of image + title + description) in a window. The user
// ticks one (or, with multi, any number), then submits; each choice is
// printed to stdout as a "<index>\t<label>" line. Each image has a zoom
// button, a loupe on its corner. Esc cancels: nothing is printed and the exit
// code is 1.
module picker;

import milktea;
import xray;
import glaze;
import std::io;
import std::core::string;
import std::collections::list;
import libc;
import supertools;

enum Kind {
	TEXT,
	IMAGE,
	CARD
}

struct Item {
	Kind kind;
	String image;
	String title;
	String desc;
	xray::Image* img; // decoded once, on first show
	bool ticked;      // in multi mode
}

const sz PAD_X      = 3; // window side margin, cells
const sz GAP_X      = 2; // between tiles, cells
const sz GAP_Y      = 1; // between grid rows, cells
const sz CARD_PAD_X = 2; // inside a tile, cells
const sz CARD_PAD_Y = 1;
const sz FOOT_H     = 3; // the footer, with None and Submit, cells
const sz MIN_ROW_H  = 9;  // a grid row's least height before the grid scrolls, cells
const sz SCROLL_GAP = 16; // kept between a tile scrolled to and the edge, points

struct Model {
	List{Item} items;
	String prompt;
	String none; // label of the "none of these" button, if any
	sz per_row;
	sz cols;
	sz rows;
	bool multi;           // any number of items can be ticked, not just one
	sz sel;               // the ticked item (in multi mode, the one the arrows are on), -1 for none yet
	milktea::Spring scroll; // points scrolled off the top, when the grid scrolls
	double scroll_to;     // where scroll is heading
	List{sz} row_h;       // each grid row's height in points, when it scrolls
	sz measured_w;        // the viewport width row_h was measured at
	supertools::Zoom zoom;
	sz zoomed; // the item the zoom shows
}

Model* g_model;

fn sz Model.header_h(&self) => self.prompt.len > 0 ? 5 : 4;

fn sz Model.grid_rows(&self) => (self.items.len() + self.per_row - 1) / self.per_row;

// fits is whether every grid row gets at least MIN_ROW_H cells when the grid
// is squeezed into the window. If so nothing scrolls: the images shrink.
fn bool Model.fits(&self) => (self.rows - self.header_h() - FOOT_H) / self.grid_rows() >= MIN_ROW_H;

// first_rows is a guess at the window's opening height, in cells: there is
// no window to solve the layout in yet. Past it, layout sizes everything,
// and a grid that does not fit shrinks or scrolls.
fn sz Model.first_rows(&self) {
	sz tile_w = (self.cols - 2 * PAD_X) / self.per_row - GAP_X - 2 * CARD_PAD_X;
	sz h      = self.header_h() + FOOT_H;
	for (sz r = 0; r < self.grid_rows(); r++) {
		sz row = 1;
		for (sz i = r * self.per_row; i < (r + 1) * self.per_row && i < (sz)self.items.len(); i++) {
			Item* it = &self.items[i];
			sz ih    = glaze::wrapped_line_count(it.title, tile_w - 4) + glaze::wrapped_line_count(it.desc, tile_w - 4);
			if (it.image.len) ih += tile_w / 2 + 1;
			if (ih > row) row = ih;
		}
		h += row + 2 * CARD_PAD_Y + GAP_Y;
	}
	return h; // supertools::window keeps it on screen
}

fn sz gap_px() => GAP_Y * supertools::CELL_H;

// vp_w and vp_h are the grid viewport's size in points.
fn sz Model.vp_w(&self) => (self.cols - 2 * PAD_X) * supertools::CELL_W;
fn sz Model.vp_h(&self) => (self.rows - (self.header_h() - 1) - FOOT_H) * supertools::CELL_H;

// measure lays the whole grid out once, offscreen, as tall as it needs, to
// learn each row's height. The window only ever lays out what fits in it,
// so a scrolling grid is drawn a slice at a time from these heights.
fn void Model.measure(&self) {
	sz w = self.vp_w();
	if (w == self.measured_w && self.row_h.len() == self.grid_rows()) return;
	milktea::Node* grid = self.rows_node(0, self.grid_rows(), false);
	grid.solve(xray::new_rect(0, 0, w, (sz)1 << 28), xray::pixel_metrics(supertools::CELL_W, supertools::CELL_H));
	self.row_h.clear();
	for (sz r = 0; r < self.grid_rows(); r++) self.row_h.push(grid.child_rect(r).h);
	self.measured_w = w;
}

fn sz Model.row_height(&self, sz r) {
	self.measure();
	return self.row_h[r];
}

// row_top is where grid row r starts, in points from the grid's top.
fn sz Model.row_top(&self, sz r) {
	sz y = 0;
	for (sz i = 0; i < r; i++) y += self.row_height(i) + gap_px();
	return y;
}

// max_scroll is how far the grid can scroll: how much of it runs past the
// bottom of its viewport, with a row of room under the last tile.
fn double Model.max_scroll(&self) {
	if (self.fits()) return 0;
	sz over = self.row_top(self.grid_rows()) - gap_px() + supertools::CELL_H - self.vp_h();
	return over > 0 ? (double)over : 0;
}

fn void Model.scroll_by(&self, double d, bool precise) {
	double to = self.scroll_to + d;
	double max = self.max_scroll();
	if (to > max) to = max;
	if (to < 0) to = 0;
	self.scroll_to = to;
	// A trackpad already moves smoothly (with momentum): follow it exactly.
	if (precise) {
		self.scroll.set(to);
	} else {
		self.scroll.update(to);
	}
	milktea::request_redraw();
}

// show_sel scrolls the ticked tile's row into view.
fn void Model.show_sel(&self) {
	if (self.sel < 0 || self.fits()) return;
	sz r     = self.sel / self.per_row;
	double top = (double)self.row_top(r);
	double h   = (double)self.row_height(r);
	double vh  = (double)self.vp_h();
	double d   = 0;
	if (top - SCROLL_GAP < self.scroll_to) d = top - SCROLL_GAP - self.scroll_to;
	if (top + h + SCROLL_GAP > self.scroll_to + vh) d = top + h + SCROLL_GAP - vh - self.scroll_to;
	if (d != 0) self.scroll_by(d, false);
}

// picture decodes the item's image the first time it is shown. A file that
// will not decode shows as a flat placeholder.
fn xray::Image* Model.picture(&self, Item* it) {
	if (!it.img) it.img = supertools::load_image(it.image) ?? supertools::placeholder();
	return it.img;
}

fn bool Model.is_ticked(&self, sz i) => self.multi ? self.items[i].ticked : i == self.sel;

fn bool Model.can_submit(&self) {
	for (sz i = 0; i < (sz)self.items.len(); i++) if (self.is_ticked(i)) return true;
	return false;
}

// submit prints every ticked item, in order, and exits.
fn void Model.submit(&self) {
	if (!self.can_submit()) return;
	for (sz i = 0; i < (sz)self.items.len(); i++) {
		if (!self.is_ticked(i)) continue;
		Item* it = &self.items[i];
		io::printfn("%d\t%s", i, it.kind == IMAGE ? it.image : it.title);
	}
	(void)io::stdout().flush();
	libc::exit(0);
}

// tick ticks item i, or in multi mode flips it.
fn void Model.tick(&self, sz i) {
	self.sel = i;
	if (self.multi) self.items[i].ticked = !self.items[i].ticked;
	milktea::request_redraw();
}

// zoom_step shows the next item with an image, d = 1, or the one before,
// d = -1, in the open zoom, wrapping round.
fn void Model.zoom_step(&self, sz d) {
	sz n = self.items.len();
	for (sz k = 1; k < n; k++) {
		sz i = ((self.zoomed + d * k) % n + n) % n;
		if (!self.items[i].image.len) continue;
		self.zoomed = i;
		self.zoom.show(self.picture(&self.items[i]));
		return;
	}
}

fn void Model.zoom_item(&self, sz i) {
	if (i < 0 || !self.items[i].image.len) return;
	self.zoomed = i;
	self.zoom.open(self.picture(&self.items[i]));
	milktea::request_redraw();
}

fn void none_clicked(void* id, String id_str, sz col, sz row) {
	io::printfn("-1\t%s", g_model.none);
	(void)io::stdout().flush();
	libc::exit(0);
}

fn void submit_clicked(void* id, String id_str, sz col, sz row) => g_model.submit();

fn void tile_clicked(void* id, String id_str, sz col, sz row) => g_model.tick((Item*)id - g_model.items.entries);

fn void zoom_btn_clicked(void* id, String id_str, sz col, sz row) => g_model.zoom_item((Item*)id - g_model.items.entries);

fn void zoom_clicked(void* id, String id_str, sz col, sz row) {
	g_model.zoom.close();
	milktea::request_redraw();
}

// thumb is an item's image across the tile, with the zoom button on its
// corner. Squeezed into the window, it shrinks to fit and keeps its shape;
// scrolling, it takes the height its width calls for.
fn milktea::Node* Model.thumb(&self, Item* it, bool fit) {
	if (fit) return milktea::zstack().fill(1).add(supertools::fitted_image(self.picture(it), &zoom_btn_clicked, it, 4));
	return milktea::zstack()
		.add(xray::image(self.picture(it)).decorate(xray::solid(supertools::rgb(0x000000)).round(4)))
		.add(supertools::zoom_corner(&zoom_btn_clicked, it));
}

// check is the tick box in front of an item's caption: round when one item
// can be ticked, square when any can.
fn milktea::Node* check(bool on, bool square) {
	xray::Decoration d = xray::solid(supertools::rgb(on ? supertools::ACCENT : supertools::BG_BOTTOM)).round(square ? 4 : 9).padding(0, 4, 0, 4);
	d = d.with_border(on ? 0 : 2, supertools::rgb(supertools::FAINT));
	return milktea::text(on ? "✓" : " ", glaze::style().foreground(supertools::rgb(0x0c0d11)).with_bold(true))
		.width(milktea::cells(1))
		.decorate(d);
}

fn String base_name(String path) {
	sz slash = -1;
	foreach (i, c : path) if (c == '/') slash = i;
	return path[slash + 1..];
}

fn milktea::Node* Model.tile(&self, sz i, bool fit) {
	Item* it             = &self.items[i];
	bool selected        = self.is_ticked(i);
	bool cursor          = self.multi && i == self.sel; // where the arrows are
	glaze::Style title_s = glaze::style().foreground(supertools::rgb(supertools::INK)).with_bold(true);
	glaze::Style desc_s  = glaze::style().foreground(supertools::rgb(supertools::MUTED));

	milktea::Node* body = milktea::vstack();
	if (fit) body.fill(1);
	if (it.image.len > 0) body.add(self.thumb(it, fit));

	String title = it.kind == IMAGE ? base_name(it.image) : it.title;
	milktea::Node* caption = milktea::vstack().fill(1).add(milktea::text(title, it.kind == IMAGE ? desc_s : title_s));
	if (it.desc.len > 0) caption.add(milktea::text(it.desc, desc_s));
	milktea::Node* foot = milktea::hstack().with_gap(2).with_padding(it.image.len > 0 ? 1 : 0, 0, 0, 1)
		.add(milktea::vstack().add(check(selected, self.multi)))
		.add(caption);
	body.add(foot);

	xray::Decoration d = xray::solid().round(12);
	if (selected) {
		d = d.with_border(2, supertools::rgb(supertools::ACCENT))
			.with_shadow(0, 0, 18, supertools::rgba(supertools::ACCENT, 90), 1);
	} else {
		d = d.with_border(cursor ? 2 : 1, supertools::rgb(cursor ? supertools::FAINT : supertools::EDGE))
			.with_shadow(0, 6, 16, supertools::rgba(0x000000, 140));
	}
	return body.with_padding(CARD_PAD_Y, CARD_PAD_X, CARD_PAD_Y, CARD_PAD_X)
		.style(glaze::style()
			.background(supertools::rgb(selected ? supertools::CARD_HOVER : supertools::CARD)), hover: glaze::style()
				.background(supertools::rgb(supertools::CARD_HOVER)))
		.decorate(d)
		.fill(1)
		.ref(it)
		.pointer(xray::PointerShape.HAND)
		.on_click(&tile_clicked);
}

// rows_node is grid rows from up to (not including) to, in a column.
fn milktea::Node* Model.rows_node(&self, sz from, sz to, bool fit) {
	milktea::Node* grid = milktea::vstack().with_gap(GAP_Y);
	for (sz r = from; r < to; r++) {
		milktea::Node* row = milktea::hstack().with_gap(GAP_X);
		if (fit) row.fill(1);
		for (sz c = 0; c < self.per_row; c++) {
			sz i = r * self.per_row + c;
			row.add(i < (sz)self.items.len() ? self.tile(i, fit) : milktea::vstack().fill(1));
		}
		grid.add(row);
	}
	return grid;
}

fn milktea::Cmd Model.init(&self) @dynamic => null;

fn void Model.move(&self, sz to) {
	if (to < 0 || to >= (sz)self.items.len()) return;
	self.sel = to;
	self.show_sel();
	milktea::request_redraw();
}

fn milktea::Cmd Model.update(&self, milktea::Msg msg) @dynamic {
	switch (msg.kind) {
		case WINDOW_SIZE:
			supertools::center_window();
			self.cols = msg.window_size.width;
			self.rows = msg.window_size.height;
			self.zoom.resize(self.cols, self.rows);
			self.scroll_by(0, true); // rows reflow: keep the scroll in range
		case KEY:
			if (msg.key.code == CTRL_C) libc::exit(1);
			if (self.zoom.active()) {
				// Only Esc closes the zoom; left and right go through the images.
				if (self.zoom.key(msg.key)) return null;
				if (msg.key.code == ESC) self.zoom.close();
				sz d = msg.key.code == LEFT ? -1 : msg.key.code == RIGHT ? 1 : 0;
				if (d != 0) self.zoom_step(d);
				return null;
			}
			sz s = self.sel;
			switch (msg.key.code) {
				case ESC: libc::exit(1);
				case ENTER: self.submit();
				case LEFT: self.move(s < 0 ? 0 : s - 1);
				case RIGHT: self.move(s + 1);
				case UP: self.move(s < 0 ? 0 : s - self.per_row);
				case DOWN: self.move(s < 0 ? 0 : s + self.per_row);
				case PAGE_UP: self.scroll_by(-(double)self.vp_h() * 0.9, false);
				case PAGE_DOWN: self.scroll_by((double)self.vp_h() * 0.9, false);
				case RUNE:
					if (msg.key.rune == 'q') libc::exit(1);
					if (msg.key.rune == 'z') self.zoom_item(s);
					if (msg.key.rune == ' ') {
						// Space ticks in multi mode; with one choice, arrows tick and space zooms.
						if (self.multi) {
							if (s >= 0) self.tick(s);
						} else {
							self.zoom_item(s);
						}
					}
				default:
			}
		case MOUSE:
			milktea::MouseMsg m = msg.mouse;
			if (self.zoom.active()) {
				self.zoom.mouse(m);
				break;
			}
			if (self.fits()) break;
			if (m.button != MOUSE_WHEEL_UP && m.button != MOUSE_WHEEL_DOWN) break;
			double d = m.scroll_dy != 0 ? -(double)m.scroll_dy : (m.button == MOUSE_WHEEL_UP ? -3.0 : 3.0) * supertools::CELL_H;
			self.scroll_by(d, m.scroll_precise);
		default:
	}
	return null;
}

fn milktea::Node* Model.view(&self) @dynamic {
	bool fit = self.fits();
	String hint = self.multi
		? "Tick any, then submit  ·  arrows, space to tick, z to zoom, enter  ·  esc to cancel"
		: "Tick one, then submit  ·  arrows, space to zoom, enter  ·  esc to cancel";
	milktea::Node* top = supertools::header(self.prompt, hint);
	milktea::Node* buttons = milktea::hstack().fill(1).with_gap(2).with_align(xray::AlignItems.ALIGN_CENTER)
		.add(milktea::vstack().fill(1));
	if (self.none.len > 0) buttons.add(supertools::button(self.none, &none_clicked));
	buttons.add(supertools::button("Submit", &submit_clicked, primary: self.can_submit()));

	// The viewport: the grid squeezed into it, or scrolled by the point.
	milktea::Node* viewport = milktea::zstack().fill(1).ref(&self.scroll).pointer(xray::PointerShape.ARROW);
	if (fit) {
		viewport.add(self.rows_node(0, self.grid_rows(), true).fill(1).with_padding(0, 0, 1, 0));
	} else {
		// A stack never lets a child run past its bottom, so the grid is
		// drawn in two layers: the row cut by the top edge, pulled up, and the
		// rows after it, starting where that row ends, placed by the heights
		// measure found. Only rows below the window are left without room. Nothing clips either layer: the
		// header is painted over them afterwards.
		sz s  = (sz)self.scroll.value();
		sz r0 = 0;
		while (r0 + 1 < self.grid_rows() && self.row_top(r0 + 1) <= s) r0++;
		sz y0 = self.row_top(r0) - s;
		sz y1 = y0 + self.row_height(r0) + gap_px();
		viewport.add(self.rows_node(r0, r0 + 1, false).width(milktea::percent(100)).at(0, y0, PX));
		if (r0 + 1 < self.grid_rows()) {
			viewport.add(self.rows_node(r0 + 1, self.grid_rows(), false).width(milktea::percent(100)).at(0, y1, PX));
		}
	}

	sz hh = self.header_h() - 1;
	milktea::Node* page = milktea::root().decorate(supertools::background())
		.add(milktea::vstack().fill(1).with_padding(hh, PAD_X, FOOT_H, PAD_X).add(viewport))
		.add(milktea::vstack().height(milktea::cells(hh)).with_padding(0, PAD_X, 0, PAD_X)
			.decorate(xray::solid(supertools::rgb(supertools::BG_TOP)))
			.block_pointer()
			.add(top))
		.add(milktea::vstack().fill(1)
			.add(milktea::vstack().fill(1))
			.add(milktea::hstack().height(milktea::cells(FOOT_H)).with_padding(0, PAD_X, 0, PAD_X)
				.with_align(xray::AlignItems.ALIGN_CENTER)
				.decorate(xray::solid(supertools::rgb(supertools::BG_BOTTOM)))
				.block_pointer()
				.add(buttons)));
	if (milktea::Node* z = self.zoom.layer(&zoom_clicked)) page.add(z);
	return page;
}
