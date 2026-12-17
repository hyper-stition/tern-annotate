-- The review panel: turns a review into a view of tern.ui nodes.
local core = require("./core")
local ui = tern.ui
local nodes = require("./nodes")
local PAGE = nodes.PAGE
local MODE_LABEL = nodes.MODE_LABEL
local mark = nodes.mark
local button = nodes.button
local unit_text_node = nodes.unit_text_node
local comment_node = nodes.comment_node

local function build_view(a)
	local n = core.counts(a)
	local by_unit, extra, orphans = {}, {}, {}
	local positions = core.positions(a.units)
	local shown = if a.only then {} else a.units
	for _, c in ipairs(a.comments) do
		local i = positions[c.unit]
		if i and not c.orphaned then
			if not by_unit[c.unit] then
				by_unit[c.unit] = {}
				if a.only then table.insert(shown, a.units[i]) end
			end
			-- Bound even a single heavily discussed unit. Overflow cards
			-- remain clickable and carry their quote on subsequent pages.
			if #by_unit[c.unit] < 3 then table.insert(by_unit[c.unit], c)
			else table.insert(extra, c) end
		else
			table.insert(orphans, c)
		end
	end
	if a.only then
		table.sort(shown, function(x, y) return positions[x.id] < positions[y.id] end)
	end
	local pages = math.max(1, math.ceil((#shown + #extra + #orphans) / PAGE))
	local page = math.min(math.max(a.page or 1, 1), pages)
	a.page = page

	local head = {
		ui.row({
			ui.badge(n.open .. " open", if n.open > 0 then "accent" else "muted"),
			ui.badge(n.pending .. " pending", if n.pending > 0 then "warning" else "muted"),
			ui.badge(n.sent .. " sent", "muted"),
			ui.badge(n.applied .. " to review", if n.applied > 0 then "success" else "muted"),
			ui.badge(n.resolved .. " done", "muted"),
		}),
		ui.row({
			button("Send " .. n.pending, if n.pending > 0 then "accent" else "muted", "send", a.id),
			button(MODE_LABEL[a.mode or "manual"], "info", "mode", a.id),
			button("Refresh", "neutral", "refresh", a.id),
		}),
		ui.row({
			button(if a.only then "all" else "commented", "neutral", "only", a.id),
			button("Copy MD", "neutral", "md", a.id),
			button("◀", "neutral", "page", a.id .. "|-1"),
			ui.badge(page .. "/" .. pages, "muted"),
			button("▶", "neutral", "page", a.id .. "|1"),
		}),
		ui.rule(a.src.fidelity or ""),
	}

	local body = {}
	local last_msg = nil
	for k = (page - 1) * PAGE + 1, math.min(page * PAGE, #shown) do
		local u = shown[k]
		if u.msg and u.msg ~= last_msg then
			last_msg = u.msg
			table.insert(body, ui.text({ ui.span(if u.role == "user" then "you" else "agent", "accent") }))
		end
		local cs = by_unit[u.id]
		local unit = mark(unit_text_node(a, u), { key = "u" .. u.id, mark = if cs then "pick" else nil })
		local target = a.id .. "|" .. u.id
		-- Click opens the kind picker; right-click offers each kind directly.
		unit.p.actions = {
			click = "add=" .. target,
			menu = { "request_edit", "ask_question", "add_note", "add_todo" },
		}
		table.insert(body, unit)
		for _, c in ipairs(cs or {}) do
			table.insert(body, comment_node(a, c))
		end
	end
	if #shown + #orphans == 0 then
		table.insert(body, ui.text({ ui.span("No paragraphs have comments yet.", "muted") }))
	end
	local function cards(list, offset, label)
		local first = math.max(1, (page - 1) * PAGE + 1 - offset)
		local last = math.min(#list, page * PAGE - offset)
		if first > last then return end
		table.insert(body, ui.rule(label))
		for i = first, last do
			local c = list[i]
			table.insert(body, ui.text({ ui.span('"' .. c.quote .. '"', "muted") }))
			table.insert(body, comment_node(a, c))
		end
	end
	cards(extra, #shown, "additional comments")
	cards(orphans, #shown + #extra, "detached (their text changed or is gone)")

	table.move(body, 1, #body, #head + 1, head)
	return ui.col(head)
end

return {
	build_view = build_view,
}
