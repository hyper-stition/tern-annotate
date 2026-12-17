-- Run via node tests/check.mjs. Test the actual module graph in plain Luau.
local files, kv, timers, blobs = {}, {}, {}, {}
local function clone(x)
	if type(x) ~= "table" then return x end
	local result = {}
	for k, v in pairs(x) do result[k] = clone(v) end
	return result
end
local function array(t) return t or {} end
local failPublish = false
local log = {}
local tern = {
	plugin = { id = "annotate", data = "data" }, runtime = {os = "linux"}, ui = {},
	now = function() return os.clock() * 1000 end, getenv = function() return "/home/test" end,
	sha256 = function(s) return s end,
	log = { warn = function(x) table.insert(log, x) end },
	timer = function(_, callback) table.insert(timers, callback) end,
	kv = { get = function(k) return clone(kv[k]) end, set = function(k, v)
		if failPublish then error("disk full") end
		kv[k] = clone(v)
	end },
	fs = { exists = function(p) return files[p] ~= nil end, mkdir = function() end,
		write = function(p, value) files[p] = value end, read = function(p) return assert(files[p]) end,
		remove = function(p) files[p] = nil end },
	json = { array = array, encode = function(t) table.insert(blobs, clone(t)) return #blobs end,
		decode = function(key) return clone(blobs[key]) end },
}
local requireModule = plugin(tern)
local core, anchor, actions = requireModule("./core"), requireModule("./anchor"), requireModule("./actions")
local prompts, sources, store = requireModule("./prompts"), requireModule("./sources"), requireModule("./store")
local events = requireModule("./events")
local function contains(s, t) assert(string.find(s, t, 1, true), t .. " missing in " .. s) end
local function review(text)
	return core.new_artifact("abc", "File", { kind = "file", path = 'a&"b', pane = 7, host = "local", session = 9 }, core.split_units(text), 0)
end
local function comment(a, i, quote) return core.new_comment(a, "edit", "<fix> & 'x'", a.units[i], 1, quote) end

assert(#core.split_units("\r\n \t\n") == 0)
local raw = "hi\n\n````lua\n\n```\n" .. string.rep("line\n", 30) .. "````\nnext\n~~~\nx\n\ny\n~~~"
local units = core.split_units(raw)
assert(#units == 4 and units[2].kind == "code_fence" and units[4].kind == "code_fence")
contains(units[2].text, "\n\n```\n")
local step = core.unit_stepper({{text = string.gsub(raw, "\n", "\r\n")}})
local crlf = step(1)
assert(not crlf)
repeat crlf = step(1) until crlf
for i, u in ipairs(units) do assert(crlf[i].id == u.id and crlf[i].text == u.text) end
assert(core.clean("\27[32m色\27[0m\27]8;;link\7here\27]8;;\27\\") == "色here")
assert(core.clip("a色b", 3) == "a" and core.clip("a色b", 4) == "a色")
assert(utf8.len(core.quote(string.rep("色", 90))))
assert(#core.split_units("| a | b |\n|---|---|\n\n| c | d |") == 1)
assert(#core.split_units("a | b\n---|---\n\nc | d") == 1)
assert(#core.split_units("Traceback (most recent call last):\n  File x\n\nValueError: bad\n\n  at foo") == 1)
assert(core.split_units("$ echo a\na", {terminal = true})[1].kind == "terminal_cmd")
assert(#core.split_units("- one\n  continued\n- two") == 2)
assert(not anchor.find_unit(units, "hi\nmissing"))
local a = review("first\n\nsame\n\nnext\n\nother\n\nsame\n\nend")
local c = comment(a, 5)
local moved = core.split_units("other\n\nsame\n\nend\n\nfirst\n\nsame\n\nnext")
assert(anchor.reanchor(a, moved).moved == 1 and c.unit == moved[2].id)
assert(anchor.reanchor(a, core.split_units("same\n\nsame")).orphaned == 1 and #core.pending(a) == 0)
c.state = "sent"
anchor.reanchor(a, core.split_units("unrelated"))
assert(c.state == "sent" and c.orphaned)
local p = review(string.rep("色", 40) .. "a <quote> b" .. string.rep("z", 60))
local pc = comment(p, 1, "<quote>")
assert(utf8.len(pc.anchor.prefix) == 32 and #pc.anchor.suffix == 32)
local selected = core.split_units("<quote>\n\n" .. p.units[1].text)
anchor.reanchor(p, selected)
assert(pc.unit == selected[2].id and not pc.orphaned)
local xml, n = prompts.format_edits(p, {pc})
assert(n == 1 and xml == prompts.format_edits(p, {pc}))
contains(xml, 'source="a&amp;&quot;b"')
contains(xml, "<quote>&lt;quote&gt;</quote>")
contains(xml, "<directive>&lt;fix&gt; &amp; &apos;x&apos;</directive>")
for i = 1, 35 do comment(p, 2) end
local bounded, included = prompts.format_edits(p, p.comments)
assert(included == 32 and string.sub(bounded, -9) == "</review>")
local huge = review(string.rep("&", 30000))
local _, oversized = prompts.format_edits(huge, {comment(huge, 1)})
assert(oversized == 0)
print("PASS structures, UTF-8, anchors, detached edits, XML and batch limits")

local sent, cards, pick, pendingRead, failAsk = {}, {}, nil, nil, false
local cx = {
	hosts = {current = function() return {kind = "local"} end}, sessions = {current = function() return {id = 9} end},
	session = { tabs = function() return {{id = 2, session = 9}} end, tab_of = function() return 2 end },
	agents = {list = function() return {{pane = 3, state = "idle"}} end,
		ask = function(_, pane, prompt) assert(pane == 3) if failAsk then error("delivery failed") end table.insert(sent, prompt) end},
	canvas = {list = function() return {} end}, toast = function(_, _, msg) table.insert(log, msg) end,
	pick = function() return { next = function(_, cb) pick = cb end } end,
}
local function answer(value)
	return { next = function(_, cb) cb(value, nil, cx) end }
end
cx.board = {
	read = function() return { next = function(_, cb) pendingRead = function()
		cb({lanes = {{id = "todo", cards = cards, complete = false, more = 0}}, more = 0}, nil, cx)
	end end } end,
	add = function(_, path, card)
		assert(path == "/home/test/general-todo.md" and card.lane == "todo")
		card.id = tostring(#cards + 1)
		table.insert(cards, card)
		return answer(card.id)
	end,
}
a = review("save me")
store.remember(a)
c = comment(a, 1)
store.touch(a, true)
assert(plugin(tern)("./store").load(a.id).comments[1].state == "open")
failPublish = true
a.target = 3
actions.send_pending(cx, a)
assert(c.state == "open" and #sent == 0)
assert(plugin(tern)("./store").load(a.id).comments[1].state == "open")
failPublish = false
a.target = nil
actions.send_pending(cx, a)
local first = pick
actions.send_pending(cx, a)
first({pane = 3}, nil, cx)
pick({pane = 3}, nil, cx)
assert(#sent == 1 and c.state == "sent")
events.agent_finished({pane = 4, result = "done"}, cx)
assert(c.state == "sent")
events.agent_finished({pane = 3, result = "failed"}, cx)
assert(c.state == "failed" and #core.pending(a) == 0)
failAsk = true
actions.send_pending(cx, a, false, {c})
assert(c.state == "failed" and #sent == 1)
failAsk = false
actions.send_pending(cx, a, false, {c})
events.agent_finished({pane = 3, result = "done"}, cx)
assert(c.state == "applied" and #sent == 2)
local t = core.new_comment(a, "todo", "file me", a.units[1], 3)
actions.file_todo(cx, a, t)
actions.file_todo(cx, a, t)
assert(t.state == "filing")
local interrupted = plugin(tern)("./store").load(a.id)
assert(interrupted.comments[2].state == "uncertain")
pendingRead()
assert(#cards == 1 and t.state == "filed")
t.card, t.state = nil, "uncertain"
actions.file_todo(cx, a, t)
pendingRead()
assert(#cards == 1 and t.state == "filed" and t.card == "1")
local reversed = comment(a, 1)
a.src.session = 10
actions.send_pending(cx, a)
assert(#sent == 2 and reversed.state == "open")
a.src.session = 9
local queued = comment(a, 1)
queued.state = "queued"
store.touch(a)
assert(plugin(tern)("./store").load(a.id).comments[4].state == "uncertain")
store.drop(a.id)
assert(not store.current(a) and not pcall(store.touch, a) and not store.load("../escape"))
print("PASS durable drafts, write failure, stale pickers, delivery, retries, reload and board deduplication")

local function fetch(src)
	local result, reason, same
	sources.fetch(cx, src, function(u, err, _, unchanged) result, reason, same = u, err, unchanged end)
	while #timers > 0 do table.remove(timers, 1)(cx) end
	return result, reason, same
end
local src = {kind = "agent", pane = 3, host = "local"}
cx.agents.transcript = function() return {{role = "assistant", text = "answer"}} end
assert(fetch(src)[1].text == "answer" and src.fidelity == "transcript")
assert(select(3, fetch(src)))
cx.agents.transcript = function() return {} end
cx.session.surface = function() return "rendered" end
assert(fetch(src)[1].text == "rendered" and src.fidelity == "surface")
cx.session.surface = function() error("old session") end
cx.session.read = function() return { lines = {"\27[31mraw\27[0m"} } end
assert(fetch(src)[1].text == "raw" and src.fidelity == "scrollback")
local f = {kind = "file", path = "/x", host = "local", pane = 5}
cx.docs = {read = function() return answer("unsaved") end}
assert(fetch(f)[1].text == "unsaved")
f.host = "remote:example"
assert(fetch(f)[1].text == "raw" and f.fidelity == "file buffer (bounded)")
assert(not sources.same_source(f, {kind = "file", path = "/x", host = "local", pane = 5}))
local b = {kind = "browser", path = "https://example.org", host = "local", pane = 6}
cx.browser = {call = function() return answer({ok = {text = "DOM"}}) end}
assert(fetch(b)[1].text == "DOM")
cx.browser.call = function() return answer({error = {message = "hidden"}}) end
tern.fetch = function(_, _, cb) cb({body = "<script>bad</script><p>Short page</p>", status = 200}) end
assert(fetch(b)[1].text == "Short page" and b.fidelity == "static HTML")
tern.fetch = function(_, _, cb) cb({body = "<script>bad</script>", status = 200}) end
local empty, message = fetch(b)
assert(not empty and message)
tern.runtime.os = "windows"
files["C:/My Folder/p.html"] = "<h2>Windows page</h2>"
b.path = "file:///C:/My%20Folder/p.html#here"
assert(fetch(b)[1].text == "## Windows page")
tern.runtime.os = "macos"
files["/Users/test/p.html"] = "<p>Local page</p>"
b.path = "file:///Users/test/p.html"
assert(fetch(b)[1].text == "Local page")
b.host = "remote:test"
assert(not fetch(b))
print("PASS transcript, cached snapshot, surface, scrollback, local/remote files and browser fallbacks")
