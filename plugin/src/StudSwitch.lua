--[[
	The fork's remote switch for Stud's laptop door (JoelBrd/stud#1746): the door creates a marker in
	ServerStorage with run-Luau, and the plugin connects or disconnects with no click. Every decision is here,
	in plain Luau with no Roblox service, so `lune run plugin/lune/StudSwitch.test.luau` tests it outside
	Studio; App/init.lua only finds the markers and writes the status object.

	Contract (the door's fixed Luau in JoelBrd/stud infra/box writes these names):
	- `ROJO_STUD_OPEN`: a Configuration with attributes Host, Port, Accept ("first" or "empty") and Nonce.
	- `ROJO_STUD_CLOSE`: a Configuration with attribute Nonce.
	- `ROJO_STUD_STATUS`: a Configuration the plugin keeps, with the attributes `StudSwitch.status` returns.
	All three are non-archivable, so a saved or published place never holds them.
]]

local StudSwitch = {}

-- The fork release this plugin ships in; the status reports it, so a stale plugin shows before a connect fails.
StudSwitch.forkVersion = "7.7.1-jb.3"

StudSwitch.openName = "ROJO_STUD_OPEN"
StudSwitch.closeName = "ROJO_STUD_CLOSE"
StudSwitch.statusName = "ROJO_STUD_STATUS"

-- A status whose Heartbeat is older than three beats means the plugin is gone or disabled.
StudSwitch.heartbeatSeconds = 5

-- Loopback only: a marker another plugin plants can't point Studio at a server elsewhere.
local LOOPBACK = { ["127.0.0.1"] = true, ["localhost"] = true }
local ACCEPT = { first = true, empty = true }

local function nonceProblem(nonce)
	if type(nonce) ~= "string" or #nonce == 0 or #nonce > 64 or string.find(nonce, "[^%w_%-]") then
		return "Nonce must be 1 to 64 letters, digits, _ or -"
	end
	return nil
end

--[[
	Reads an open marker's attributes. Returns the request, or nil and why it was refused.
	`Accept = "first"` takes the first diff whatever it holds: the door asks for it only on the connect right
	after it opened a freshly built place, whose diff is what that build already holds. `"empty"` takes only an
	empty diff, so any other connect never applies a surprise.
]]
function StudSwitch.readOpen(attributes)
	local host, port, accept, nonce = attributes.Host, attributes.Port, attributes.Accept, attributes.Nonce
	local problem = nonceProblem(nonce)
	if problem then
		return nil, problem
	end
	if type(host) ~= "string" or not LOOPBACK[host] then
		return nil, string.format("Host must be 127.0.0.1 or localhost, not %s", tostring(host))
	end
	if type(port) ~= "number" or port % 1 ~= 0 or port < 1 or port > 65535 then
		return nil, string.format("Port must be a whole number from 1 to 65535, not %s", tostring(port))
	end
	if type(accept) ~= "string" or not ACCEPT[accept] then
		return nil, string.format('Accept must be "first" or "empty", not %s', tostring(accept))
	end
	return { host = host, port = tostring(port), accept = accept, nonce = nonce }, nil
end

-- Reads a close marker's attributes: its nonce, or nil and why it was refused.
function StudSwitch.readClose(attributes)
	local problem = nonceProblem(attributes.Nonce)
	if problem then
		return nil, problem
	end
	return attributes.Nonce, nil
end

-- How many instances a PatchSet adds, updates and removes.
function StudSwitch.countPatch(patch)
	local counts = { add = 0, update = 0, remove = 0 }
	for _ in patch.added do
		counts.add += 1
	end
	for _ in patch.updated do
		counts.update += 1
	end
	for _ in patch.removed do
		counts.remove += 1
	end
	return counts
end

--[[
	Why a switch connect must not take this server's info, or nil. A project's `gameId` or `placeId` would make the
	plugin set the door's place to that game's ids once the first diff is accepted (ServeSession's
	`__applyGameAndPlaceId`), after the door checked the place is an unpublished one.
]]
function StudSwitch.serverProblem(serverInfo)
	if serverInfo.gameId ~= nil or serverInfo.placeId ~= nil then
		return string.format(
			"the project sets gameId %s and placeId %s; a door connect takes only a project that sets neither",
			tostring(serverInfo.gameId),
			tostring(serverInfo.placeId)
		)
	end
	return nil
end

-- Whether a switch connect takes its first diff: "Accept", or "Abort" and the reason the status shows.
function StudSwitch.decide(accept, counts)
	if accept == "first" or (counts.add == 0 and counts.update == 0 and counts.remove == 0) then
		return "Accept", nil
	end
	return "Abort",
		string.format(
			"the first diff is not empty (add %d, update %d, remove %d), and this connect takes only an empty one",
			counts.add,
			counts.update,
			counts.remove
		)
end

--[[
	The status object's next attributes, from its last ones (nil at the start) and one event:
	`{ kind = "connecting", nonce = ... }`, `{ kind = "firstDiff", counts = ..., accepted = ... }`,
	`{ kind = "connected", project = ..., address = ... }`, `{ kind = "disconnected", error = ... }`
	(error nil for a plain disconnect), `{ kind = "refused", error = ..., nonce = ... }` for a marker it couldn't
	read (its nonce, when that is a string, so the door sees the refusal of its own marker), or
	`{ kind = "heartbeat" }`. `now` is the Unix time, passed in.
]]
function StudSwitch.status(last, event, now)
	local s = table.clone(last or {
		State = "idle",
		Connected = false,
		Project = "",
		Address = "",
		LastError = "",
		Nonce = "",
		FirstDiffAdd = -1,
		FirstDiffUpdate = -1,
		FirstDiffRemove = -1,
		FirstDiffAccepted = false,
	})
	s.PluginVersion = StudSwitch.forkVersion
	s.Heartbeat = now
	local kind = event.kind
	if kind == "connecting" then
		s.State, s.Connected, s.Nonce, s.LastError = "connecting", false, event.nonce or "", ""
		s.FirstDiffAdd, s.FirstDiffUpdate, s.FirstDiffRemove, s.FirstDiffAccepted = -1, -1, -1, false
	elseif kind == "firstDiff" then
		s.FirstDiffAdd, s.FirstDiffUpdate, s.FirstDiffRemove =
			event.counts.add, event.counts.update, event.counts.remove
		s.FirstDiffAccepted = event.accepted
	elseif kind == "connected" then
		s.State, s.Connected, s.Project, s.Address = "connected", true, event.project, event.address
	elseif kind == "disconnected" then
		s.Connected = false
		if event.error ~= nil then
			s.State, s.LastError = "error", tostring(event.error)
		else
			s.State = "idle"
		end
	elseif kind == "refused" then
		s.State, s.LastError = "error", event.error
		if type(event.nonce) == "string" then
			s.Nonce = event.nonce
		end
	elseif kind ~= "heartbeat" then
		error("StudSwitch.status: unknown event " .. tostring(kind))
	end
	return s
end

return StudSwitch
