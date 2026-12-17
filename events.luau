-- Event handlers: canvas clicks, agent completion, batch ticks, Carly exports.
local core = require("./core")
local prompts = require("./prompts")
local nodes = require("./nodes")
local MENU_KIND = nodes.MENU_KIND
local unit_of_node = nodes.unit_of_node
local MODES = nodes.MODES
local store = require("./store")
local load_index = store.load_index
local load = store.load
local sorted_index = store.sorted_index
local panel = require("./panel")
local commit = panel.commit
local actions = require("./actions")
local send_pending = actions.send_pending
local flows = require("./flows")
local prompt_comment = flows.prompt_comment
local add_flow = flows.add_flow
local comment_flow = flows.comment_flow
local reviews = require("./reviews")
local refresh = reviews.refresh

local BATCH_N = 3 -- batch mode: send when this many edits are pending…

local BATCH_IDLE = 120 -- …or after this many seconds without a new comment

-- Process at most one candidate review per callback. Iterate a stable
-- index snapshot, but reload and recheck eligibility before acting.
local function each_review(cx, eligible, visit)
	local idx, i = load_index(), 0
	local function step(cx2)
		while i < #idx do
			i += 1
			local e = idx[i]
			if eligible(e) then
				local a = load(e.id)
				if a then visit(cx2, a) end
				if i < #idx then tern.timer(1, step) end
				return
			end
		end
	end
	step(cx)
end

local function agent_finished(ev, cx)
	each_review(cx, function(e)
		return (e.sent or 0) > 0 and (not e.target or e.target == ev.pane)
	end, function(cx2, a)
		local n = 0
		for _, c in ipairs(a.comments) do
			if c.state == "sent" and (c.pane or a.target) == ev.pane then
				n += 1
				c.state = if ev.result == "done" then "applied" else "failed"
			end
		end
		if n > 0 and commit(cx2, a) then
			if ev.result == "done" then
				cx2:toast("success", n .. " edits ready for review", a.title)
				if a.mode == "immediate" and core.counts(a).pending > 0 then send_pending(cx2, a, true) end
			else
				cx2:toast("error", "Agent " .. ev.result, "Click failed edits to retry.")
			end
		end
	end)
end

local function canvas_action(ev, cx)
	if ev.owner ~= tern.plugin.id then
		return false
	end
	local aid, rest = string.match(ev.value or "", "^([^|]*)|?(.*)$")
	if not aid or aid == "" then
		aid = string.match(ev.about or "", "annotate:(%w+)%.")
	end
	local a = load(aid or "")
	if not a then
		cx:toast("error", "That review is gone", "Its file was deleted.")
		return true
	end
	if ev.act == "add" or MENU_KIND[ev.act] then
		local u = if ev.act == "add" then core.unit_by_id(a, rest) else unit_of_node(a, ev.node or "")
		if u and ev.act == "add" then
			add_flow(cx, a, u)
		elseif u then
			prompt_comment(cx, a, u, MENU_KIND[ev.act], nil)
		end
	elseif ev.act == "cm" then
		local c = core.find_comment(a, rest)
		if c then
			comment_flow(cx, a, c)
		end
	elseif ev.act == "send" then
		send_pending(cx, a)
	elseif ev.act == "mode" then
		local cur = 1
		for i, m in ipairs(MODES) do
			if m == (a.mode or "manual") then
				cur = i
			end
		end
		a.mode = MODES[cur % #MODES + 1]
		commit(cx, a)
		if a.mode == "immediate" then
			send_pending(cx, a, true)
		end
	elseif ev.act == "refresh" then
		refresh(cx, a)
	elseif ev.act == "only" then
		a.only = not a.only
		a.page = 1
		panel.redraw(cx, a)
	elseif ev.act == "md" then
		cx:copy(prompts.to_markdown(a))
		cx:toast("success", "Annotations copied as Markdown", a.title)
	elseif ev.act == "page" then
		a.page = (a.page or 1) + (tonumber(rest) or 0)
		panel.redraw(cx, a)
	else
		return false
	end
	return true
end

local function tick(cx)
	each_review(cx, function(e)
		return e.mode == "batch" and (e.pending or 0) > 0
			and (e.pending >= BATCH_N or os.time() - (e.ts or 0) >= BATCH_IDLE)
	end, function(cx2, a)
		if a.mode == "batch" and (core.counts(a).pending >= BATCH_N or os.time() - a.activity >= BATCH_IDLE) then
			send_pending(cx2, a, true)
		end
	end)
end

local function answer(review, comment, text, cx)
	local a = load(review or "")
	local c = a and core.find_comment(a, comment or "")
	if not c or c.kind ~= "question" or c.state ~= "asking" or type(text) ~= "string" or text == "" then
		return false
	end
	core.reply(c, "carly", text, os.time())
	c.state = "answered"
	return commit(cx, a)
end

local function annotations()
	local out = {}
	for _, e in ipairs(sorted_index()) do
		table.insert(out, { id = e.id, title = e.title, pending = e.pending or 0, sent = e.sent or 0, applied = e.applied or 0 })
	end
	return out
end

return {
	agent_finished = agent_finished,
	canvas_action = canvas_action,
	tick = tick,
	answer = answer,
	annotations = annotations,
}
