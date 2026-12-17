-- Pure logic for the annotate plugin: no Tern APIs, so it can be tested alone.
--
-- An artifact is a frozen snapshot of some block, split into units, plus the
-- comments made on it:
--   { id, title, src = {kind, pane?, path?, cwd?}, units = {{id, text, role?, msg?}},
--     comments = {{id, unit, quote, kind, state, thread = {{who, text, ts}}, ts, orphaned?}},
--     mode = "manual" | "immediate" | "batch", target?, activity }
-- Comment kinds: edit (sent to an agent), question (answered by a side agent),
-- note (private), todo (becomes a board card).
-- Open edits are drafts; queued is written before submission. Never infer
-- completion from a changed source. See actions and events for transitions.

local core = {}

local B36 = "0123456789abcdefghijklmnopqrstuvwxyz"

function core.hash(s)
	local h = 5381
	for i = 1, #s do
		h = (h * 33 + string.byte(s, i)) % 4294967296
	end
	return h
end

function core.b36(n)
	if n == 0 then
		return "0"
	end
	local out = {}
	while n > 0 do
		local d = n % 36
		table.insert(out, 1, string.sub(B36, d + 1, d + 1))
		n = (n - d) // 36
	end
	return table.concat(out)
end

function core.trim(s)
	local first = string.find(s, "%S")
	if not first then return "" end
	local last = #s
	while last > first and string.match(s, "^%s", last) do last -= 1 end
	return string.sub(s, first, last)
end

-- Byte caps are also boundaries for JSON and canvas strings.
function core.clip(s, n)
	if #s <= n then return s end
	return string.sub(s, 1, (utf8.offset(s, 0, n + 1) or n + 1) - 1)
end

function core.clean(text)
	if string.find(text, "\r", 1, true) then
		text = string.gsub(text, "\r\n?", "\n")
	end
	if string.find(text, "\27", 1, true) then
		text = string.gsub(text, "\27%][^\7\27]*\7", "")
		text = string.gsub(text, "\27%][^\7\27]*\27\\", "")
		text = string.gsub(text, "\27%[[0-?]*[ -/]*[@-~]", "")
	end
	return text
end

function core.norm(s)
	return core.trim((string.gsub(s, "%s+", " ")))
end

-- A short, single-line quote of a unit, for anchoring and display.
function core.quote(text, n)
	n = n or 160
	local q = core.norm(text)
	if #q > n then
		q = core.clip(q, n) .. "…"
	end
	return q
end

local function unquote(q)
	return (string.gsub(q, "…$", ""))
end
core.unquote = unquote

-- Line budget includes blank lines. Keep structural units intact even when
-- longer than max_lines; ordinary prose is flushed as we go.
function core.unit_stepper(work, opts)
	local max_lines = (opts and opts.max_lines) or 12
	local seen, units = {}, {}
	local wi, pos, text, w = 0, 1, nil, nil
	local cur, kind, fence, blanks = {}, nil, nil, 0

	local function flush()
		if #cur == 0 then return end
		local t = table.concat(cur, "\n")
		local h = core.hash(core.norm(t))
		local count = (seen[h] or 0) + 1
		seen[h] = count
		local id = core.b36(h)
		if count > 1 then id ..= "." .. count end
		table.insert(units, { id = id, text = t, role = w.role, msg = w.msg, kind = kind })
		table.clear(cur)
		kind, fence, blanks = nil, nil, 0
	end

	local function push(line)
		if fence then
			table.insert(cur, line)
			local close = string.match(line, "^%s*([`~]+)%s*$")
			if close and #close >= #fence and not string.find(close, "[^" .. string.sub(fence, 1, 1) .. "]") then flush() end
			return
		end
		if line == "" then
			if kind == "table" or kind == "stack_trace" then blanks += 1 else flush() end
			return
		end
		-- Plain prose needs no Markdown tokenization.
		if (not kind or kind == "paragraph") and not w.terminal and string.match(line, "^%a")
			and not string.find(line, "[|:]") and not string.match(line, "^Traceback") and not string.match(line, "^at%s") then
			if #cur >= max_lines then flush() end
			kind = "paragraph"
			table.insert(cur, line)
			return
		end
		local run = string.match(line, "^%s*(```+)") or string.match(line, "^%s*(~~~+)")
		if run then
			flush()
			kind, fence = "code_fence", run
		elseif not string.find(line, "%S") then
			if kind == "table" or kind == "stack_trace" then blanks += 1 else flush() end
			return
		else
			local nextKind = "paragraph"
			if string.match(line, "^%s*|") or string.match(line, "|.*|") or string.match(line, "%s|%s")
				or string.find(line, "-|-", 1, true) then
				nextKind = "table"
			elseif string.match(line, "^%s*Traceback") or string.match(line, "^%s*at%s+")
				or string.match(line, "^%s*Caused by:") or string.match(line, "^%s*stack traceback:")
				or string.match(line, "^%s*[%w_.]+Error:") or string.match(line, "^%s*[%w_.]+Exception:")
				or (kind == "stack_trace" and (blanks == 0 or string.match(line, "^%s") or string.match(line, "^During handling"))) then
				nextKind = "stack_trace"
			elseif string.match(line, "^%s*[-*+]%s") or string.match(line, "^%s*%d+[.)]%s") then
				flush()
				nextKind = "list_item"
			elseif kind == "list_item" and string.match(line, "^%s") then
				nextKind = kind
			elseif w.terminal then
				if string.match(line, "^%s*[$#>]%s") or string.match(line, "^PS .->%s") then flush() end
				nextKind = "terminal_cmd"
			end
			if nextKind ~= kind or (#cur >= max_lines and (kind == "paragraph" or kind == "terminal_cmd")) then flush() end
			kind = nextKind
			if blanks > 0 then
				line = string.rep("\n", blanks) .. line
				blanks = 0
			end
		end
		table.insert(cur, line)
	end

	return function(budget)
		local n = 0
		while n < budget do
			if not text then
				wi += 1
				w = work[wi]
				if not w then return units end
				text, pos = core.clean(w.text or ""), 1
			end
			local e = string.find(text, "\n", pos, true)
			if e then
				push(string.sub(text, pos, e - 1))
				pos = e + 1
			else
				if pos <= #text then push(string.sub(text, pos)) end
				flush()
				text = nil
			end
			n += 1
		end
		return nil
	end
end

function core.split_units(text, opts)
	opts = opts or {}
	return core.unit_stepper({ { text = text, role = opts.role, msg = opts.msg, terminal = opts.terminal } }, opts)(math.huge)
end

-- Units of a chat transcript; each unit remembers its message number and role.
function core.units_from_messages(msgs)
	local work = {}
	for i, m in ipairs(msgs) do
		table.insert(work, { text = m.text or "", role = m.role, msg = i })
	end
	return core.unit_stepper(work)(math.huge)
end

-- Snapshot arrays are immutable except when appending a pasted selection.
local indexes = setmetatable({}, { __mode = "k" })
function core.positions(units)
	local index = indexes[units]
	if not index then
		index = { [0] = 0 }
		indexes[units] = index
	end
	for i = index[0] + 1, #units do index[units[i].id] = i end
	index[0] = #units
	return index
end

function core.unit_by_id(a, id)
	local i = core.positions(a.units)[id]
	return a.units[i], i
end

local function context(text, left)
	local at = utf8.offset(text, if left then -32 else 33)
	if not at then return text end
	return if left then string.sub(text, at) else string.sub(text, 1, at - 1)
end

function core.anchor(units, i, exact)
	local u = units[i]
	local start, finish = string.find(u.text, exact, 1, true)
	local prev = if i > 1 then units[i - 1].text else ""
	local nextText = if i < #units then units[i + 1].text else ""
	return {
		hash = string.match(u.id, "^[^.]+"), kind = u.kind or "paragraph", role = u.role,
		prefix = context(if start and start > 1 then string.sub(u.text, 1, start - 1) else prev, true),
		suffix = context(if finish and finish < #u.text then string.sub(u.text, finish + 1) else nextText, false),
		exact = exact, selection = exact ~= u.text,
	}
end

function core.new_artifact(id, title, src, units, now)
	return {
		id = id,
		title = title,
		src = src,
		units = units,
		comments = {},
		mode = "manual",
		created = now,
		activity = now,
	}
end

-- `quote` (optional) is the exact passage commented on, when narrower than the unit.
function core.new_comment(a, kind, text, unit, now, quote)
	a.serial = (a.serial or #a.comments) + 1
	local c = {
		id = "c" .. core.b36(a.serial) .. "x" .. core.b36(core.hash(a.id .. ":" .. now .. ":" .. text)),
		anchor = core.anchor(a.units, core.positions(a.units)[unit.id], quote or unit.text),
		unit = unit.id,
		quote = core.quote(quote or unit.text),
		kind = kind,
		state = "open",
		thread = { { who = "you", text = text, ts = now } },
		ts = now,
	}
	table.insert(a.comments, c)
	a.activity = now
	return c
end

function core.find_comment(a, id)
	for i, c in ipairs(a.comments) do
		if c.id == id then
			return c, i
		end
	end
	return nil, nil
end

function core.reply(c, who, text, now)
	table.insert(c.thread, { who = who, text = text, ts = now })
end

-- Comments of `a` waiting to be sent to an agent.
function core.pending(a)
	local out = {}
	for _, c in ipairs(a.comments) do
		if c.kind == "edit" and c.state == "open" and not c.orphaned then
			table.insert(out, c)
		end
	end
	return out
end

function core.counts(a)
	local n = { total = #a.comments, open = 0, pending = 0, sent = 0, applied = 0, resolved = 0 }
	for _, c in ipairs(a.comments) do
		if c.state == "resolved" or c.state == "filed" then
			n.resolved = n.resolved + 1
		else
			n.open = n.open + 1
		end
		if c.state == "sent" then
			n.sent = n.sent + 1
		elseif c.state == "applied" then
			n.applied = n.applied + 1
		end
		if c.kind == "edit" and c.state == "open" and not c.orphaned then
			n.pending = n.pending + 1
		end
	end
	return n
end

return core
