-- The review panel as a canvas: find, redraw, open.
local core = require("./core")
local view = require("./view")
local build_view = view.build_view
local store = require("./store")
local touch = store.touch

local function find_canvas(cx, id)
	local tag = "annotate:" .. id .. "."
	local ok, canvases = pcall(function() return cx.canvas:list() end)
	if not ok then return nil end
	for _, c in ipairs(canvases) do
		if c.owner == tern.plugin.id and string.find(c.about or "", tag, 1, true) then
			return c.pane
		end
	end
	return nil
end

local function canvas_error(cx, err)
	tern.log.warn("annotate: canvas: " .. tostring(err))
	cx:toast("error", "Review panel unavailable", "Reattach the window or update Tern. " .. tostring(err))
end

local function redraw(cx, a)
	local pane = find_canvas(cx, a.id)
	if pane then
		local ok, err = pcall(function() cx.canvas:set(pane, { view = build_view(a) }) end)
		if not ok then canvas_error(cx, err) end
	end
end

local function save(cx, a, units)
	local ok, err = pcall(touch, a, units)
	if not ok then cx:toast("error", "Review not saved", tostring(err)) end
	return ok
end

local function commit(cx, a, units)
	if not save(cx, a, units) then return false end
	redraw(cx, a)
	return true
end

local ABOUT = "Click a paragraph to comment on it (edit, question, note or to-do). Click a comment to reply, "
	.. "resolve, send, make it a to-do or delete it. Send sends the pending edit comments to an agent; the mode "
	.. "button cycles manual, immediate and batched sending; Refresh re-reads the source and re-attaches comments."

local function open_review(cx, a, over)
	local pane = find_canvas(cx, a.id)
	if pane then
		cx.layout:focus(pane)
		return
	end
	local title = "Review: " .. a.title
	if #title > 78 then
		title = core.clip(title, 77) .. "…"
	end
	local ok, p, err = pcall(function()
		return cx.canvas:open({
			title = title, about = "annotate:" .. a.id .. ". " .. ABOUT,
			view = build_view(a), how = "beside", focus = true,
		})
	end)
	if not ok or not p then
		canvas_error(cx, if ok then err else p)
		return
	end
	if tern.kv.get("float") == true then
		pcall(function()
			cx.layout:float(p, over, "br")
		end)
	end
end

return {
	find_canvas = find_canvas,
	commit = commit,
	save = save,
	redraw = redraw,
	open_review = open_review,
}
