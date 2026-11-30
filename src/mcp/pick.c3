// The `pick` tool, served by `supertools --mcp`.
module supertools::mcp;

import supertools;
import picker;
import std::core::dstring;
import std::core::string;
import std::collections::object;
import std::collections::list;

const String PICK_SCHEMA = $embed("pick.json");

// call_pick turns the tool's arguments into a picker command line, runs it,
// and reads back the choice.
fn String call_pick(String self_path, Object* a) {
	if (!a.has_key("items")) return error_result("items is required");
	Object* items = a.get("items")!!;
	if (!items.is_array() || items.get_len() == 0) return error_result("items must be a non-empty array");

	List{String} argv;
	argv.tinit();
	argv.push(self_path);
	argv.push("picker");
	String prompt = opt_string(a, "prompt");
	if (prompt.len) {
		argv.push("--prompt");
		argv.push(prompt);
	}
	String none = opt_string(a, "none");
	if (none.len) {
		argv.push("--none");
		argv.push(none);
	}
	String title = opt_string(a, "title");
	if (title.len) {
		argv.push("--title");
		argv.push(title);
	}
	bool multi = a.has_key("multiple") && (a.get_bool("multiple") ?? false);
	if (multi) argv.push("--multi");
	if (a.has_key("columns")) {
		argv.push("--cols");
		argv.push(string::tformat("%d", a.get_int("columns") ?? 3));
	}
	for (sz i = 0; i < items.get_len(); i++) {
		Object* it = items.get_at(i);
		if (!it.is_map()) return error_result(string::tformat("items[%d] must be an object", i));
		String image = opt_string(it, "image");
		String t     = opt_string(it, "title");
		String desc  = opt_string(it, "description");
		if (image.len && !t.len && !desc.len) {
			argv.push("--image");
			argv.push(image);
		} else if (!image.len && !desc.len && t.len) {
			argv.push("--text");
			argv.push(t);
		} else if (t.len || image.len) {
			argv.push("--card");
			argv.push(image);
			argv.push(t);
			argv.push(desc);
		} else {
			return error_result(string::tformat("items[%d] needs an image or a title", i));
		}
	}

	Run? run = run_self(argv.array_view());
	if (catch err = run) return error_result(string::tformat("could not start picker: %s", err));
	CInt code  = run.code;
	String out = run.out;

	if (code == 1 && out.len == 0) return tool_result(`{"choice":"cancelled"}`);
	if (code != 0 || out.len == 0) {
		return error_result(string::tformat("picker failed (exit %d): %s", code, run.err));
	}
	// One "<index>\t<label>" line per ticked item; "-1\t<label>" for none.
	List{long} indices;
	indices.tinit();
	List{String} labels;
	labels.tinit();
	foreach (line : out.tsplit("\n")) {
		sz? tab = line.index_of_char('\t');
		if (catch tab) return error_result(string::tformat("unexpected picker output: %s", out));
		indices.push(line[:tab].to_long() ?? -2);
		labels.push(line[tab + 1..]);
	}
	DString s = dstring::temp();
	if (indices[0] < 0) {
		s.append(`{"choice":"none","label":`);
		supertools::json_str(&s, labels[0]);
	} else if (!multi) {
		s.appendf(`{"choice":"option","index":%d,"label":`, indices[0]);
		supertools::json_str(&s, labels[0]);
	} else {
		s.append(`{"choice":"option","indices":[`);
		foreach (i, n : indices) s.appendf(i ? ",%d" : "%d", n);
		s.append(`],"labels":[`);
		foreach (i, l : labels) {
			if (i) s.append(',');
			supertools::json_str(&s, l);
		}
		s.append(']');
	}
	s.append('}');
	return tool_result(s.str_view());
}

fn Tool pick_tool() => { "pick", PICK_SCHEMA, &call_pick };
