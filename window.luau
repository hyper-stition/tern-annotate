-- Annotate: comments on a snapshot of any block (an agent's reply, a file, a web
-- page, a terminal). Edit comments go to an agent on demand or in batches,
-- questions go to Carly, to-dos become cards on the general-todo board.
--
-- Native require JIT-compiles even cold command paths on the UI thread.
-- Compile plugin-owned modules to bytecode once per VM, without waiting
-- for repaint timers. Module names come only from literal relative imports.
local started = tern.now()
local modules = {}
local function load_module(name)
	if modules[name] then return modules[name] end
	local stem = assert(string.match(name, "^%./(%w+)$"), "invalid module name")
	local source = tern.fs.read(tern.plugin.dir .. "/" .. stem .. ".luau", 256 * 1024)
	local chunk, err = loadstring("local require = ...; " .. source, "=" .. stem)
	if not chunk then error(err) end
	modules[name] = chunk(load_module)
	return modules[name]
end
local events = load_module("./events")
local commands = load_module("./commands")
local TICK_MS = 60000

-- What Carly is told (her context hook has a 4 ms budget, so it only returns this
-- string; a timer recomputes it from the index).
local summary = nil
local function update_summary()
	local idx = tern.kv.get("index")
	summary = nil
	if type(idx) ~= "table" then
		return
	end
	local p, s, r = 0, 0, 0
	for _, e in ipairs(idx) do
		p += e.pending or 0
		s += e.sent or 0
		r += e.applied or 0
	end
	if p + s + r > 0 then
		summary = string.format("Annotate: %d pending edit comments, %d sent, %d revisions to review.", p, s, r)
	end
end

tern.on("agent_finished", events.agent_finished)
tern.on("canvas_action", events.canvas_action)

local function tick(cx)
	tern.timer(TICK_MS, tick)
	update_summary()
	if cx then
		events.tick(cx)
	end
end
tern.timer(TICK_MS, tick)
update_summary()

-- Carly can see what is waiting.
tern.carly.context(function(_cx)
	return summary
end)

tern.carly.export("annotations", {
	sig = "annotations(): { { id: string, title: string, pending: number, sent: number, applied: number } }",
	doc = "Lists annotation reviews with their counts of pending edit comments, comments sent to an agent and revisions awaiting review.",
}, function(_cx, _call)
	return events.annotations()
end)

tern.carly.export("answer", {
	sig = "answer(review: string, comment: string, text: string): boolean",
	doc = "Saves text as Carly's answer in the thread of a question comment of an annotation review and marks it answered. Returns false when the review or comment no longer exists.",
}, function(review, comment, text, cx, _call)
	return events.answer(review, comment, text, cx)
end)

-- id, palette title, icon, default chords.
local COMMANDS = {
	{ "capture", "Annotate this block…", "sparkle", { "ctrl+alt+a" } },
	{ "capture_selection", "Annotate copied text…", "sparkle", { "ctrl+alt+y" } },
	{ "review", "Open annotation review…", "sparkle", nil },
	{ "send", "Send pending annotation comments", "sparkle", nil },
	{ "export", "Copy annotations as Markdown…", "sparkle", nil },
	{ "delete", "Delete an annotation review…", "sparkle", nil },
	{ "todo_add", "Add to-do…", "success", { "ctrl+alt+n" } },
	{ "todo_open", "Open general to-do (floating)", "success", { "ctrl+alt+b" } },
}
for _, c in ipairs(COMMANDS) do
	local id = c[1]
	tern.command({
		id = id,
		title = c[2],
		icon = c[3],
		keys = c[4],
		run = commands["cmd_" .. id],
	})
end
tern.log.info(string.format("annotate: ready in %.2f ms", tern.now() - started))
