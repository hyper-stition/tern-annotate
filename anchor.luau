--!strict
local core = require("./core")
local anchor = {}

export type Unit = { id: string, text: string, kind: string?, role: string?, msg: number? }
export type Comment = {
	id: string, unit: string, kind: string, state: string, quote: string, orphaned: boolean?,
	anchor: { exact: string, prefix: string, suffix: string, hash: string, kind: string, role: string?, selection: boolean? }?,
	thread: {{ who: string, text: string, ts: number }}, ts: number, sent_ts: number?,
	pane: number?, card: string?,
}
export type Review = { id: string, title: string, units: {Unit}, comments: {Comment},
	src: { pane: number?, kind: string, path: string?, host: string?, session: number?, fidelity: string? },
	activity: number, target: number?, mode: string, page: number? }

-- Never claim the first line alone matches a multi-paragraph selection.
function anchor.find_unit(units: {Unit}, text: string): Unit?
	local needle = core.norm(text)
	if needle == "" then return nil end
	for i = #units, 1, -1 do
		if string.find(core.norm(units[i].text), needle, 1, true) then return units[i] end
	end
	return nil
end

-- Match in a private plan so clicks never see half a refresh. Repeated
-- paragraphs can acquire each other's occurrence IDs: prefer context and
-- detach ties, even if the old ordinal still exists.
function anchor.reanchor(a: Review, units: {Unit}, checkpoint: (() -> ())?)
	local stats = { kept = 0, moved = 0, orphaned = 0 }
	local exact: {[string]: {number}} = {}
	local normalized: {string} = {}
	local function pause(i: number)
		if checkpoint and i % 128 == 0 then checkpoint() end
	end
	local positions = core.positions(units)
	local indexed = false
	local function locate(c: Comment): number?
		local ref = c.anchor
		local q: string = if ref then ref.exact else core.unquote(c.quote)
		if q == "" then return nil end
		local pos = positions[c.unit]
		if pos and units[pos].text == q and not string.find(c.unit, ".", 1, true)
			and not positions[c.unit .. ".2"] and (not ref or not ref.role or ref.role == units[pos].role) then
			return pos
		end
		if not indexed then
			for i, u in ipairs(units) do
				local matches = exact[u.text]
				if matches then table.insert(matches, i) else exact[u.text] = {i} end
				pause(i)
			end
			indexed = true
		end
		-- A selection inside a longer unit can itself be a complete unit
		-- elsewhere. Search both in that case, not just the whole-unit hits.
		local whole = if ref and ref.selection then nil else exact[q]
		local needle = if whole then "" else core.norm(q)
		local best, score, tied = nil :: number?, -1, false
		for k = 1, if whole then #whole else #units do
			pause(k)
			local i = if whole then whole[k] else k
			local u = units[i]
			if ref and ref.role and u.role ~= ref.role then continue end
			if not whole then
				normalized[i] = normalized[i] or core.norm(u.text)
				if needle == "" or not string.find(normalized[i], needle, 1, true) then continue end
			end
			local points = 0
			if ref then
				local candidate = core.anchor(units, i, q)
				if candidate.hash == ref.hash then points += 2 end
				if candidate.kind == ref.kind then points += 1 end
				if ref.prefix ~= "" and candidate.prefix == ref.prefix then points += 4 end
				if ref.suffix ~= "" and candidate.suffix == ref.suffix then points += 4 end
			end
			if points > score then best, score, tied = i, points, false
			elseif points == score then tied = true end
		end
		return if tied then nil else best
	end
	local plan: {[Comment]: number} = {}
	for i, c in ipairs(a.comments) do
		plan[c] = locate(c) or 0
		pause(i)
	end
	for _, c in ipairs(a.comments) do
		local u = units[plan[c]]
		if not u then
			c.orphaned = true
			stats.orphaned += 1
		else
			if u.id == c.unit then stats.kept += 1 else stats.moved += 1 end
			c.unit, c.orphaned = u.id, nil
		end
	end
	a.units = units
	return stats
end

return anchor
