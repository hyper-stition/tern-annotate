-- A KV index entry publishes a pair of completed files. Alternate slots so
-- a crash while writing cannot corrupt the last published review. Never
-- overwrite the snapshot just to add a comment. Legacy files use slot 0.
local core = require("./core")
local dir = tern.plugin.data .. "/artifacts/"
local arts = setmetatable({}, { __mode = "v" })
local revisions = setmetatable({}, { __mode = "k" })
local recent = {}
local function cache(a, rev)
	arts[a.id], revisions[a] = a, rev
	table.insert(recent, a)
	if #recent > 8 then table.remove(recent, 1) end
end

local function load_index()
	return tern.kv.get("index") or tern.json.array()
end

local function entry(idx, id)
	for i, e in ipairs(idx) do
		if e.id == id then return e, i end
	end
	return nil, #idx + 1
end

local function path(id, units, slot)
	return dir .. id .. (if units then ".units" else "") .. (if slot == 1 then ".1" else "") .. ".json"
end

local function remember(a)
	cache(a, -1)
end

local function current(a)
	if arts[a.id] ~= a then return false end
	local e = entry(load_index(), a.id)
	return revisions[a] == (if e then e.rev or 0 else -1)
end

local function touch(a, units)
	local idx = load_index()
	local prev, i = entry(idx, a.id)
	local rev = if prev then prev.rev or 0 else -1
	if arts[a.id] ~= a or revisions[a] ~= rev then
		error("This review was deleted or changed in another window. Reopen it before editing.")
	end
	local n = core.counts(a)
	local e = {
		id = a.id, title = a.title, ts = a.activity or a.created, mode = a.mode,
		pending = n.pending, sent = n.sent, applied = n.applied, target = a.target,
		src_pane = a.src.pane, src_kind = a.src.kind, host = a.src.host, session = a.src.session,
		path = a.src.path, rev = rev + 1, meta = if prev then 1 - (prev.meta or 0) else 0,
		units = if prev then prev.units or 0 else 0,
	}
	if not prev then tern.fs.mkdir(dir) end
	if units or not prev or (prev.units == nil and not tern.fs.exists(path(a.id, true, 0))) then
		if prev then e.units = 1 - e.units end
		tern.fs.write(path(a.id, true, e.units), tern.json.encode(a.units))
	end
	local meta = table.clone(a)
	meta.units = nil
	tern.fs.write(path(a.id, false, e.meta), tern.json.encode(meta))
	idx[i] = e
	tern.kv.set("index", idx)
	revisions[a] = e.rev
end

local function load(id)
	if type(id) ~= "string" or not string.match(id, "^%w+$") then return nil end
	local e = entry(load_index(), id)
	if not e then return nil end
	local cached = arts[id]
	if cached and revisions[cached] == (e.rev or 0) then return cached end
	local ok, a = pcall(function()
		local meta = tern.json.decode(tern.fs.read(path(id, false, e.meta)))
		assert(meta.id == id and meta.src, "invalid review")
		if not meta.units then meta.units = tern.json.decode(tern.fs.read(path(id, true, e.units))) end
		assert(type(meta.units) == "table", "invalid snapshot")
		meta.comments = meta.comments or tern.json.array()
		for _, c in ipairs(meta.comments) do
			c.thread = c.thread or tern.json.array()
			-- Delivery may have succeeded before the VM stopped. A retry must
			-- be explicit, never an automatic repeat on the next batch tick.
			if c.state == "queued" or c.state == "filing" then c.state = "uncertain" end
		end
		return meta
	end)
	if not ok then
		tern.log.warn("annotate: unreadable review " .. id .. ": " .. tostring(a))
		return nil
	end
	cache(a, e.rev or 0)
	return a
end

local function sorted_index()
	local idx = load_index()
	table.sort(idx, function(x, y) return (x.ts or 0) > (y.ts or 0) end)
	return idx
end

local function drop(id)
	local idx = load_index()
	local e, i = entry(idx, id)
	if not e then return end
	table.remove(idx, i)
	tern.kv.set("index", idx)
	arts[id] = nil
	for slot = 0, 1 do
		pcall(tern.fs.remove, path(id, false, slot))
		pcall(tern.fs.remove, path(id, true, slot))
	end
end

return { load_index = load_index, touch = touch, load = load, sorted_index = sorted_index,
	remember = remember, current = current, drop = drop }
