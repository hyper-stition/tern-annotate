--!strict
local core = require("./core")
local prompts = require("./prompts")
local panel = require("./panel")
local store = require("./store")
local sources = require("./sources")
local anchor = require("./anchor")
type Review = anchor.Review
type Comment = anchor.Comment

local function in_scope(cx: WindowCx, a: Review): boolean
	local host, session = sources.scope(cx)
	return a.src.host == host and a.src.session == session
end

-- Agent lists span all hosts and sessions; never send a file path to an
-- agent from a different one. A busy target could finish an unrelated turn.
local function agents(cx: WindowCx): {AgentBlock}
	local session = cx.sessions:current().id
	local tabs: {[number]: boolean} = {}
	for _, tab in ipairs(cx.session:tabs()) do
		if tab.session == session then tabs[tab.id] = true end
	end
	local result: {AgentBlock} = {}
	for _, agent in ipairs(cx.agents:list()) do
		local tab = cx.session:tab_of(agent.pane)
		if tab and tabs[tab] and agent.state ~= "exited" then table.insert(result, agent) end
	end
	return result
end

local function send_pending(cx: WindowCx, a: Review, auto: boolean?, only: {Comment}?)
	if not in_scope(cx, a) then
		if not auto then cx:toast("error", "Return to the source session", "Refresh legacy reviews before sending.") end
		return
	end
	local list: {Comment} = only or core.pending(a)
	if #list == 0 then
		if not auto then cx:toast("info", "No attached open edits", "Click failed edits to retry individually.") end
		return
	end
	local function go(cx2: WindowCx, pane: number)
		if not store.current(a) or not in_scope(cx2, a) then return end
		local idle = false
		for _, ag in ipairs(agents(cx2)) do
			if ag.pane == pane and ag.state == "idle" then idle = true end
		end
		for _, e in ipairs(store.load_index()) do
			if (e.sent or 0) > 0 and (e.target == pane or e.id == a.id) then idle = false end
		end
		if not idle then
			if not auto then cx2:toast("info", "Agent busy or unavailable", "Edits remain pending. Send again when idle.") end
			return
		end
		-- Picker callbacks can race with another send, deletion, or resolution.
		local selected: {Comment} = {}
		local wanted: {[Comment]: boolean} = {}
		for _, c in ipairs(list) do wanted[c] = true end
		for _, c in ipairs(a.comments) do
			if wanted[c] and c.kind == "edit" and not c.orphaned and (c.state == "open"
				or (only and (c.state == "failed" or c.state == "uncertain"))) then table.insert(selected, c) end
		end
		if #selected == 0 then return end
		local prompt, count = prompts.format_edits(a, selected)
		if count == 0 then
			cx2:toast("error", "Edit exceeds batch limit", "Use a shorter selection or copy Markdown.")
			return
		end
		local old: {string} = {}
		for i = 1, count do
			local c = selected[i]
			old[i], c.state = c.state, "queued"
		end
		if not panel.save(cx2, a) then
			for i = 1, count do selected[i].state = old[i] end
			return
		end
		local ok, err = pcall(function() cx2.agents:ask(pane, prompt) end)
		local now = os.time()
		for i = 1, count do
			local c = selected[i]
			c.state = if ok then "sent" else "failed"
			if ok then c.sent_ts, c.pane = now, pane end
		end
		if ok then a.target, a.activity = pane, now end
		if not panel.commit(cx2, a) then return end
		if not ok then
			cx2:toast("error", "Could not send; click to retry", tostring(err))
			return
		end
		cx2:toast("success", "Sent " .. count .. " to agent #" .. pane, if count < #selected then "More edits remain pending." else nil)
	end
	local target = a.target or (if a.src.kind == "agent" then a.src.pane else nil)
	local items: {PickItem} = {}
	for _, ag in ipairs(agents(cx)) do
		if ag.pane == target then return go(cx, ag.pane) end
		if ag.state == "idle" then
			local name = if type(ag.model) == "string" then ag.model elseif type(ag.command) == "string" then ag.command else "agent"
			table.insert(items, { label = "#" .. ag.pane .. " " .. name, detail = tostring(ag.cwd), pane = ag.pane })
		end
	end
	if auto then return end
	if #items == 0 then return cx:toast("error", "No idle agent in this session") end
	cx:pick({ items = items, placeholder = "Send to which agent?", action = "send" }):next(function(item, _, cx2)
		if item and cx2 then go(cx2, item.pane) end
	end)
end

local function ask_question(cx: WindowCx, a: Review, c: Comment)
	c.state = "asking"
	if not panel.commit(cx, a) then return end
	local hint = "Save your answer with your lua tool: await(plugins['annotate'].answer('" .. a.id
		.. "', '" .. c.id .. "', <your answer, as a Lua string>)). Then show me the answer."
	local ok, err = pcall(function() cx:ask_carly(prompts.format_question(a, c, hint)) end)
	if not ok then
		c.state = "failed"
		panel.commit(cx, a)
		cx:toast("error", "Could not ask Carly", tostring(err))
	end
end

-- The desktop board API accepts local paths only. Do not reinterpret a
-- remote home or relative path on this machine.
local function general_board(cx: WindowCx): string?
	if cx.hosts:current().kind ~= "local" then
		cx:toast("error", "Boards require a local session", "Switch to the local host to use the general board.")
		return nil
	end
	local path = tern.kv.get("general_board")
	if type(path) == "string" and path ~= "" then return path end
	local home = tern.getenv(if tern.runtime.os == "windows" then "USERPROFILE" else "HOME")
	if not home then
		cx:toast("error", "Set general_board to a local path")
		return nil
	end
	return home .. "/general-todo.md"
end

type Outcome = (WindowCx, string?) -> ()
local function add_card(cx: WindowCx, path: string, text: string, done: Outcome?, tag: string?, valid: (() -> boolean)?)
	local function finish(cx2: WindowCx, id: string?, err: string?)
		if done then done(cx2, id) end
		if id then cx2:toast("success", "To-do on board", path)
		else cx2:toast("error", "Could not file to-do", err) end
	end
	cx.board:read(path, { rows = 500, max_chars = 64000 }):next(function(snap, err, cx2)
		if not cx2 or (valid and not valid()) then return end
		if not snap and tern.fs.exists(path) then return finish(cx2, nil, err) end
		local lane: string? = nil
		if snap then
			local partial = (snap.more or 0) > 0
			for _, l in ipairs(snap.lanes) do
				if not lane and not l.complete then lane = l.id end
				if (l.more or 0) > 0 then partial = true end
				if tag then
					for _, card in ipairs(l.cards) do
						if table.find(card.tags, tag) then return finish(cx2, card.id, nil) end
					end
				end
			end
			if partial and tag then return finish(cx2, nil, "Board truncated; cannot rule out a duplicate.") end
		end
		local tags = if tag then { "annotate", tag } else nil
		cx2.board:add(path, { lane = lane or "Todo", text = text, tags = tags }):next(function(id, failure, cx3)
			if cx3 then finish(cx3, id, failure) end
		end)
	end)
end

local function file_todo(cx: WindowCx, a: Review, c: Comment)
	if c.card or c.state == "filing" or c.state == "filed" or not store.current(a) then return end
	local path = general_board(cx)
	if not path then
		panel.commit(cx, a)
		return
	end
	local previous = c.state
	c.state = "filing"
	if not panel.commit(cx, a) then
		c.state = previous
		return
	end
	local function valid(): boolean
		return store.current(a) and c.state == "filing" and table.find(a.comments, c) ~= nil
	end
	add_card(cx, path, prompts.todo_text(c), function(cx2, id)
		if not valid() then return end
		c.card = id
		c.state = if id then "filed" else "failed"
		panel.commit(cx2, a)
	end, "annotation-" .. a.id .. "-" .. c.id, valid)
end

return { send_pending = send_pending, ask_question = ask_question, general_board = general_board, add_card = add_card, file_todo = file_todo }
