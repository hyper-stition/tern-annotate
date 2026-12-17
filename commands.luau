--!strict
-- Palette command bodies.
local core = require("./core")
local anchor = require("./anchor")
local prompts = require("./prompts")
local store = require("./store")
local drop = store.drop
local panel = require("./panel")
local find_canvas = panel.find_canvas
local commit = panel.commit
local open_review = panel.open_review
local actions = require("./actions")
local send_pending = actions.send_pending
local general_board = actions.general_board
local add_card = actions.add_card
local flows = require("./flows")
local add_flow = flows.add_flow
local reviews = require("./reviews")
local refresh = reviews.refresh
local pick_artifact = reviews.pick_artifact
local open_source = reviews.open_source
local review_of_canvas = reviews.review_of_canvas

type Review = anchor.Review
local function cmd_capture(cx: WindowCx)
	local pane = cx.session:focused()
	if not pane then
		cx:toast("error", "No block is focused")
		return
	end
	local own = review_of_canvas(cx, pane)
	if own then
		-- Already in a review panel: re-read its source rather than annotate the panel.
		refresh(cx, own)
		return
	end
	open_source(cx, pane, function(cx2, a)
		open_review(cx2, a, pane)
	end)
end

-- Prefer the selection held by the focused pane. File ranges and older
-- daemons still use the paste prompt; no shell clipboard process.
local function cmd_capture_selection(cx: WindowCx)
	local pane = cx.session:focused()
	if not pane then
		cx:toast("error", "No block is focused")
		return
	end
	local own = review_of_canvas(cx, pane)
	local function annotate(pasted: string?, cx2: WindowCx)
		local text = core.clip(core.trim(core.clean(pasted or "")), 20000)
		if text == "" then
			return
		end
		local function comment_on(cx3: WindowCx, a: Review)
			local u = anchor.find_unit(a.units, text)
			if not u then
				-- Not in the block's text (the page changed, or it spans blocks): keep the
				-- passage as a paragraph of its own so the comment still has a place.
				local passage: anchor.Unit = { id = "sel" .. string.sub(tern.sha256(text), 1, 20), text = text, kind = "paragraph" }
				u = passage
				table.insert(a.units, passage)
				if not commit(cx3, a, true) then return end
			end
			add_flow(cx3, a, u, text)
		end
		if own then
			comment_on(cx2, own)
			return
		end
		open_source(cx2, pane, function(cx3, a)
			open_review(cx3, a, pane)
			comment_on(cx3, a)
		end, true)
	end
	local ok, selection = pcall(function() return cx.session:selection(pane, { max_chars = 20000 }) end)
	if ok and selection and selection.text ~= "" then
		annotate(selection.text, cx)
	else
		cx:prompt({ placeholder = "Paste the highlighted text", action = "annotate" }):next(function(pasted, _, cx2)
			if cx2 then annotate(pasted, cx2) end
		end)
	end
end

local function cmd_review(cx: WindowCx)
	pick_artifact(cx, "Open which review?", function(cx2, a)
		open_review(cx2, a, cx2.session:focused())
	end)
end

local function cmd_send(cx: WindowCx)
	pick_artifact(cx, "Send which review's comments?", function(cx2, a)
		send_pending(cx2, a)
	end)
end

local function cmd_export(cx: WindowCx)
	pick_artifact(cx, "Copy which review?", function(cx2, a)
		cx2:copy(prompts.to_markdown(a))
		cx2:toast("success", "Annotations copied as Markdown", a.title)
	end)
end

local function cmd_delete(cx: WindowCx)
	pick_artifact(cx, "Delete which review?", function(cx2: WindowCx, a: Review)
		cx2:pick({
			items = { { label = "Delete “" .. a.title .. "” and its comments", yes = true }, { label = "Cancel", yes = false } },
			placeholder = "Really delete?",
			action = "confirm",
		}):next(function(item, _e, cx3)
			if not (item and item.yes and cx3 and store.current(a)) then
				return
			end
			local pane = find_canvas(cx3, a.id)
			if pane then
				cx3.layout:close(pane)
			end
			drop(a.id)
			cx3:toast("success", "Deleted", a.title)
		end)
	end)
end

local function cmd_todo_add(cx: WindowCx)
	cx:prompt({ placeholder = "New to-do…", action = "add" }):next(function(text, _e, cx2)
		if cx2 and text and core.trim(text) ~= "" then
			local path = general_board(cx2)
			if path then add_card(cx2, path, core.trim(text), nil, nil, nil) end
		end
	end)
end

local function cmd_todo_open(cx: WindowCx)
	local path = general_board(cx)
	if path then cx.board:open(path, { how = "pip" }) end
end

return {
	cmd_capture = cmd_capture,
	cmd_capture_selection = cmd_capture_selection,
	cmd_review = cmd_review,
	cmd_send = cmd_send,
	cmd_export = cmd_export,
	cmd_delete = cmd_delete,
	cmd_todo_add = cmd_todo_add,
	cmd_todo_open = cmd_todo_open,
}
