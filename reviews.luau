local core = require("./core")
local anchor = require("./anchor")
local store = require("./store")
local panel = require("./panel")
local sources = require("./sources")

-- Only the latest capture of a pane may publish. A continuation always uses
-- the cx it received, never the one that started the fetch.
local active = {}
local function capture(cx, src, a, cb, lenient)
	local pane = src.pane
	active[pane] = src
	if a then src.digest = a.src.digest end
	local function valid(cx2)
		if active[pane] ~= src then return false end
		if (a and not store.current(a)) or not sources.same_source(src, sources.src_of(cx2, pane)) then
			active[pane] = nil
			cx2:toast("error", "Source changed during capture", "The previous snapshot was kept.")
			return false
		end
		return true
	end
	sources.fetch(cx, src, function(units, err, cx2, unchanged)
		if not valid(cx2) then return end
		if unchanged then
			active[pane] = nil
			cb(cx2, a, "Source unchanged")
			return
		end
		if not units then
			active[pane] = nil
			if not lenient then
				cx2:toast("error", "Nothing to annotate", err)
				return
			end
			if a then
				cb(cx2, a)
				return
			end
			src.fidelity, src.digest = "selection only", nil
			units = tern.json.array()
		end
		if not a then
			local title = src.title or ("block " .. pane)
			local id = string.sub(tern.sha256(table.concat({src.host, src.session, pane, tern.now(), title}, ":")), 1, 20)
			a = core.new_artifact(id, title, src, tern.json.array(units), os.time())
			a.comments = tern.json.array()
			store.remember(a)
			if src.kind == "agent" or src.kind == "terminal" then a.page = #units end
			active[pane] = nil
			if panel.save(cx2, a, true) then cb(cx2, a) end
			return
		end
		local deadline, count = 0, #a.comments
		local function checkpoint()
			if tern.now() >= deadline then coroutine.yield() end
		end
		local task = coroutine.create(function() return anchor.reanchor(a, units, checkpoint) end)
		local function advance(cx3)
			if not valid(cx3) then return end
			if #a.comments ~= count then
				active[pane] = nil
				cx3:toast("info", "Comments changed; refresh again")
				return
			end
			deadline = tern.now() + 7
			local ok, stats = coroutine.resume(task)
			if not ok then
				active[pane] = nil
				error(stats)
			end
			if not stats then
				tern.timer(1, advance)
				return
			end
			active[pane] = nil
			a.src, a.title = src, src.title or a.title
			if panel.commit(cx3, a, true) then
				cb(cx3, a, string.format("%d kept, %d moved, %d detached", stats.kept, stats.moved, stats.orphaned))
			end
		end
		advance(cx2)
	end)
end

local function refresh(cx, a)
	local src = sources.src_of(cx, a.src.pane)
	local old = a.src
	local legacy = not old.host and src.host == "local" and old.kind == src.kind and old.path == src.path
	if not legacy and not sources.same_source(old, src) then
		cx:toast("error", "Original block unavailable", "Return to its host, session and source. The snapshot was kept.")
		return
	end
	capture(cx, src, a, function(cx2, _, detail) cx2:toast("info", "Refreshed", detail) end)
end

local function pick_artifact(cx, placeholder, cb)
	local items = {}
	for _, e in ipairs(store.sorted_index()) do
		table.insert(items, {
			label = e.title,
			detail = string.format("%s · %d pending · %d sent · %d to review", e.host or "legacy", e.pending or 0, e.sent or 0, e.applied or 0),
			id = e.id,
		})
	end
	local function open(item, _, cx2)
		if not item then return end
		local a = store.load(item.id)
		if a then cb(cx2, a) else cx2:toast("error", "Cannot read this review", "See the plugin log.") end
	end
	if #items == 0 then cx:toast("info", "No annotation reviews yet", "Use Annotate this block first.")
	elseif #items == 1 then open(items[1], nil, cx)
	else cx:pick({ items = items, placeholder = placeholder, action = "open" }):next(open) end
end

local function open_source(cx, pane, cb, lenient)
	local src = sources.src_of(cx, pane)
	local existing
	for _, e in ipairs(store.sorted_index()) do
		if e.src_pane == pane and e.src_kind == src.kind and e.host == src.host and e.session == src.session and e.path == src.path then
			existing = store.load(e.id)
			if not existing then
				cx:toast("error", "Cannot read the previous review")
				return
			end
			break
		end
	end
	capture(cx, src, existing, cb, lenient)
end

local function review_of_canvas(cx, pane)
	local ok, c = pcall(function() return cx.canvas:get(pane) end)
	if ok and c and c.owner == tern.plugin.id then
		local id = string.match(c.about or "", "annotate:(%w+)%.")
		return id and store.load(id)
	end
	return nil
end

return { refresh = refresh, pick_artifact = pick_artifact, open_source = open_source, review_of_canvas = review_of_canvas }
