-- Reading blocks (and the clipboard) into units.
local core = require("./core")
local html = require("./html")

local MAX_CHARS = 60000 -- byte cap, never split a codepoint
local function scope(cx)
	local host = cx.hosts:current()
	return if host.kind == "local" then "local" else "remote:" .. (host.address or host.name), cx.sessions:current().id
end

local function src_of(cx, pane)
	local info = cx.session:pane(pane)
	local host, session = scope(cx)
	local src = { kind = "block", pane = pane, host = host, session = session }
	if info then
		src.kind, src.cwd, src.title = info.kind or "block", info.cwd, info.title
		if src.kind == "browser" then src.path = info.url
		elseif src.kind == "file" then src.path = info.path end
	end
	return src
end

local function same_source(x, y)
	return x.pane == y.pane and x.kind == y.kind and x.path == y.path
		and x.host == y.host and x.session == y.session
end

-- Page text out of a browser snapshot answer.
local function page_text(ok)
	if type(ok) == "string" then
		return ok
	end
	if type(ok) ~= "table" then
		return nil
	end
	for _, k in ipairs({ "text", "snapshot", "tree", "content" }) do
		if type(ok[k]) == "string" then
			return ok[k]
		end
	end
	return nil
end

local function cut(text)
	if #text > MAX_CHARS then
		return core.clip(text, MAX_CHARS) .. "\n\n[Snapshot truncated.]"
	end
	return text
end

-- Splits `work` (see core.unit_stepper) in slices short enough for a window
-- hook, then calls cb(units, nil, cx).
local function split_sliced(cx, work, cb, src, fidelity)
	src.fidelity = fidelity
	-- Length-prefix message boundaries so equal concatenations with different
	-- roles or groupings never reuse a previous parse.
	local parts = {}
	for _, w in ipairs(work) do
		table.insert(parts, (w.role or "") .. ":" .. (w.msg or 0) .. ":" .. #w.text .. ":")
		table.insert(parts, w.text)
	end
	local digest = tern.sha256(fidelity .. table.concat(parts))
	if src.digest == digest then
		cb(nil, nil, cx, true)
		return
	end
	src.digest = digest
	local step = core.unit_stepper(work)
	local function run(cx2)
		local t0 = tern.now()
		repeat
			local units = step(150)
			if units then
				if #units == 0 then cb(nil, "No text available. Use Annotate copied text.", cx2)
				else cb(units, nil, cx2) end
				return
			end
		until tern.now() - t0 > 10
		tern.timer(1, run)
	end
	run(cx)
end

-- Runs `step` (one small piece of work; returns true when finished) in slices of
-- about 10 ms across timer ticks, then done(cx).
local function sliced(cx, step, done)
	local function run(cx2)
		local t0 = tern.now()
		repeat
			if step() then
				done(cx2)
				return
			end
		until tern.now() - t0 > 10
		tern.timer(1, run)
	end
	run(cx)
end

local NO_TEXT = "No page text available. Show the page or use Annotate copied text (Ctrl+Alt+Y)."

-- HTML in, units out (via cb), in slices short enough for a window hook.
local function page_from_html(cx, body, cb, src)
	body = core.clip(body, 300000)
	local title = html.title(body)
	if title then
		title = core.trim(html.to_text(title))
	end
	local ti, stage, ci, chunks, pieces = 1, 1, 1, nil, {}
	local function step()
		if ti <= #html.DROP then
			body = html.drop_blocks(body, html.DROP[ti])
			ti = ti + 1
			return false
		end
		if stage == 1 then
			body = html.strip_comments(body)
			chunks = html.chunks(body, 20000)
			stage = 2
			return false
		end
		if ci <= #chunks then
			table.insert(pieces, html.to_text(chunks[ci]))
			ci = ci + 1
			return false
		end
		return true
	end
	sliced(cx, step, function(cx2)
		local text = html.join(pieces, title)
		if not string.find(text, "%S") or (title and core.trim(text) == "# " .. title) then
			cb(nil, NO_TEXT, cx2)
			return
		end
		split_sliced(cx2, { { text = cut(text) } }, cb, src, "static HTML")
	end)
end

-- No local filesystem or network fallback on behalf of a remote pane.
local function page_via_http(cx, src, cb)
	local url = src.path or ""
	if src.host ~= "local" then
		cb(nil, NO_TEXT, cx)
		return
	end
	if string.sub(url, 1, 8) == "file:///" then
		local path = string.gsub(string.sub(url, 8), "[?#].*$", "")
		path = string.gsub(path, "%%(%x%x)", function(hex) return string.char(tonumber(hex, 16) :: number) end)
		if tern.runtime.os == "windows" then path = string.gsub(path, "^/(%a:)", "%1") end
		local ok, body = pcall(tern.fs.read, path, 2000000)
		if ok then page_from_html(cx, body, cb, src) else cb(nil, NO_TEXT, cx) end
		return
	end
	if not string.match(url, "^https?://") then
		cb(nil, NO_TEXT, cx)
		return
	end
	tern.fetch(url, { timeout_ms = 15000 }, function(res)
		tern.timer(1, function(cx2)
			if res.error or (res.status or 0) >= 400 or not res.body then
				cb(nil, "Page unavailable. Use Annotate copied text. " .. tostring(res.error or res.status), cx2)
			else
				page_from_html(cx2, res.body, cb, src)
			end
		end)
	end)
end

local function fetch(cx, src, cb)
	local pane = src.pane
	local function text(value, fidelity, cx2, terminal)
		if type(value) ~= "string" or not string.find(value, "%S") then return false end
		split_sliced(cx2, { { text = cut(value), terminal = terminal } }, cb, src, fidelity)
		return true
	end
	if src.kind == "agent" then
		local ok, msgs = pcall(function() return cx.agents:transcript(pane, { last = 400 }) end)
		if ok and type(msgs) == "table" then
			local work, total, first = {}, 0, #msgs + 1
			for i = #msgs, 1, -1 do
				local size = #(msgs[i].text or "")
				if total + size > MAX_CHARS and total > 0 then break end
				first, total = i, total + size
			end
			for i = first, #msgs do
				local m = msgs[i]
				if m.text and string.find(m.text, "%S") then
					table.insert(work, { text = cut(m.text), role = m.role, msg = i })
				end
			end
			if #work > 0 then
				split_sliced(cx, work, cb, src, "transcript")
				return
			end
		end
	end
	if src.kind == "agent" or src.kind == "terminal" then
		local ok, surface = pcall(function()
			return cx.session:surface(pane, { as = "text", nodes = 3000, max_chars = MAX_CHARS })
		end)
		if ok and text(surface, "surface", cx) then return end
	end
	if src.kind == "browser" then
		local ok, request = pcall(function()
			return cx.browser:call({ op = "snapshot", block = pane, mode = "text", format = "text", nodes = 3000 })
		end)
		if ok and request then
			request:next(function(r, _, cx2)
				if not text(page_text(r and r.ok), "browser DOM", cx2) then page_via_http(cx2, src, cb) end
			end)
		else page_via_http(cx, src, cb) end
		return
	end
	if src.kind == "file" then
		local function buffer(cx2)
			local ok, r = pcall(function()
				return cx2.session:read(pane, { from = 1, lines = 2000, max_chars = MAX_CHARS })
			end)
			if ok and r and r.lines and text(table.concat(r.lines, "\n"), "file buffer (bounded)", cx2) then return end
			cb(nil, "No readable file buffer. Open the text file or use Annotate copied text.", cx2)
		end
		if src.host == "local" and src.path then
			local ok, request = pcall(function() return cx.docs:read(src.path) end)
			if ok and request then
				request:next(function(value, _, cx2)
					if not text(value, "document", cx2) then buffer(cx2) end
				end)
				return
			end
		end
		buffer(cx)
		return
	end
	local tty = src.kind == "agent" or src.kind == "terminal"
	local ok, r = pcall(function()
		return cx.session:read(pane, { as = if tty then "table" else "text", max_chars = MAX_CHARS, lines = 2000, scrollback = true })
	end)
	if ok and type(r) == "table" and r.lines then r = table.concat(r.lines, "\n") end
	if ok and text(r, if tty then "scrollback" else "block text", cx, tty) then return end
	cb(nil, "No readable text. Show the block or use Annotate copied text.", cx)
end

return { src_of = src_of, scope = scope, same_source = same_source, fetch = fetch }
