-- Same Luau VM, same capped document. UI builders return ordinary nodes so
-- this measures view construction, not Tern's renderer, disk or IPC.
local function node() return { p = {} } end
local tern = { ui = setmetatable({}, { __index = function() return node end }) }
local lines = {}
for i = 1, 4000 do lines[i] = "Unit " .. i end
local text = table.concat(lines, "\n\n")
local function bench(make)
	local requireModule = make(tern)
	local core = requireModule("./core")
	local view = requireModule("./view")
	local anchor = requireModule("./anchor")
	local units = core.split_units(text)
	local a = core.new_artifact("bench", "Bench", { kind = "file" }, units, 1)
	core.new_comment(a, "edit", "revise", units[3999], 2)
	local function time(n, f)
		f()
		local samples = {}
		for j = 1, 5 do
			local start = os.clock()
			for i = 1, n do f(i) end
			samples[j] = (os.clock() - start) * 1e6 / n
		end
		table.sort(samples)
		return samples[3]
	end
	local lookup = time(if make == original then 250 else 50000, function(i)
		local index = 4000 - ((i or 1) % 100)
		assert(core.unit_by_id(a, units[index].id) == units[index])
	end)
	local redraw = time(25, function() view.build_view(a) end)
	local refresh = time(10, function() assert(anchor.reanchor(a, units).kept == 1) end)
	local cold = time(10, function() assert(anchor.reanchor(a, table.clone(units)).kept == 1) end)
	local parse = time(3, function() assert(#core.split_units(text) == 4000) end)
	return { lookup, redraw, refresh, cold, parse }
end
local old, new = bench(original), bench(plugin)
print(#text, "bytes, 4000 units (median of 5, us/op)")
for i, name in ipairs({"lookup", "redraw", "reanchor (warm)", "reanchor (fresh array)", "parse"}) do
	print(string.format("%s: %.3f -> %.3f (%.2fx)", name, old[i], new[i], old[i] / new[i]))
end
