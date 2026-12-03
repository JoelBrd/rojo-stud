-- Tests plugin/src/StudSwitch.lua outside Studio: `lune run plugin/lune/StudSwitch.test.luau`, run by CI's
-- "Plugin switch" job. Exits non-zero on the first failed case.
local StudSwitch = require("../src/StudSwitch")

local failures = 0
local function case(name: string, fn: () -> ())
	local ok, err = pcall(fn)
	if ok then
		print("pass " .. name)
	else
		failures += 1
		print("FAIL " .. name .. ": " .. tostring(err))
	end
end

local function eq(got: any, want: any, what: string?)
	if got ~= want then
		error(string.format("%s: got %s, want %s", what or "value", tostring(got), tostring(want)), 2)
	end
end

local good = { Host = "127.0.0.1", Port = 34872, Accept = "first", Nonce = "n-42" }
local function with(changes: { [string]: any })
	local attributes = table.clone(good)
	for k, v in changes do
		attributes[k] = v
	end
	return attributes
end

case("an open marker with loopback host, port, accept and nonce is read", function()
	local request, problem = StudSwitch.readOpen(good)
	eq(problem, nil, "problem")
	eq(request.host, "127.0.0.1", "host")
	eq(request.port, "34872", "port")
	eq(request.accept, "first", "accept")
	eq(request.nonce, "n-42", "nonce")
end)

case("localhost is loopback too", function()
	local request = StudSwitch.readOpen(with({ Host = "localhost" }))
	eq(request.host, "localhost", "host")
end)

case("a host off the loopback is refused", function()
	for _, host in { "10.0.0.2", "example.com", "127.0.0.1.example.com", 127 } do
		local request, problem = StudSwitch.readOpen(with({ Host = host }))
		eq(request, nil, "request for " .. tostring(host))
		assert(string.find(problem, "Host must be", 1, true), problem)
	end
end)

case("a port that is not a whole number from 1 to 65535 is refused", function()
	for _, port in { 0, 65536, 34872.5, "34872", -1 } do
		local request, problem = StudSwitch.readOpen(with({ Port = port }))
		eq(request, nil, "request for " .. tostring(port))
		assert(string.find(problem, "Port must be", 1, true), problem)
	end
end)

case("an accept word other than first or empty is refused", function()
	for _, accept in { "always", "", true } do
		local request, problem = StudSwitch.readOpen(with({ Accept = accept }))
		eq(request, nil, "request for " .. tostring(accept))
		assert(string.find(problem, "Accept must be", 1, true), problem)
	end
end)

case("a missing, long or odd nonce is refused on both markers", function()
	for _, nonce in { "", string.rep("a", 65), "a b", "a;b" } do
		eq(StudSwitch.readOpen(with({ Nonce = nonce })), nil, "open nonce " .. nonce)
		eq(StudSwitch.readClose({ Nonce = nonce }), nil, "close nonce " .. nonce)
	end
	eq(StudSwitch.readOpen({ Host = "127.0.0.1", Port = 34872, Accept = "first" }), nil, "no nonce")
	eq(StudSwitch.readClose({}), nil, "close with no nonce")
end)

case("a close marker gives its nonce", function()
	eq(StudSwitch.readClose({ Nonce = "c-1" }), "c-1", "nonce")
end)

case("countPatch counts adds by key and updates and removes by entry", function()
	local counts = StudSwitch.countPatch({
		added = { a = {}, b = {} },
		updated = { {}, {}, {} },
		removed = { {} },
	})
	eq(counts.add, 2, "add")
	eq(counts.update, 3, "update")
	eq(counts.remove, 1, "remove")
end)

local none = { add = 0, update = 0, remove = 0 }
local some = { add = 1, update = 0, remove = 2 }

case("accept first takes any first diff, removals included", function()
	eq(StudSwitch.decide("first", some), "Accept", "decision")
	eq(StudSwitch.decide("first", none), "Accept", "decision")
end)

case("accept empty takes an empty diff and aborts any other, naming its counts", function()
	eq(StudSwitch.decide("empty", none), "Accept", "empty")
	local decision, reason = StudSwitch.decide("empty", some)
	eq(decision, "Abort", "decision")
	assert(string.find(reason, "add 1, update 0, remove 2", 1, true), reason)
end)

case("a server that sets a game or place id is refused; one that sets neither is not", function()
	eq(StudSwitch.serverProblem({ projectName = "p" }), nil, "neither")
	for _, info in { { gameId = 1 }, { placeId = 2 }, { gameId = 1, placeId = 2 } } do
		local problem = StudSwitch.serverProblem(info)
		assert(problem ~= nil and string.find(problem, "sets neither", 1, true), tostring(problem))
	end
end)

case("the status starts idle and always names the fork version and the time", function()
	local s = StudSwitch.status(nil, { kind = "heartbeat" }, 100)
	eq(s.State, "idle", "state")
	eq(s.Connected, false, "connected")
	eq(s.PluginVersion, StudSwitch.forkVersion, "version")
	eq(s.Heartbeat, 100, "heartbeat")
	eq(s.FirstDiffAdd, -1, "no first diff yet")
end)

case("a switch connect walks connecting, first diff, connected", function()
	local s = StudSwitch.status(nil, { kind = "connecting", nonce = "n-1" }, 1)
	eq(s.State, "connecting", "state")
	eq(s.Nonce, "n-1", "nonce")
	s = StudSwitch.status(s, { kind = "firstDiff", counts = some, accepted = true }, 2)
	eq(s.FirstDiffAdd, 1, "add")
	eq(s.FirstDiffRemove, 2, "remove")
	eq(s.FirstDiffAccepted, true, "accepted")
	s = StudSwitch.status(s, { kind = "connected", project = "_fixture", address = "127.0.0.1:34872" }, 3)
	eq(s.State, "connected", "state")
	eq(s.Connected, true, "connected")
	eq(s.Project, "_fixture", "project")
	eq(s.FirstDiffAdd, 1, "counts kept once connected")
end)

case("a new connect clears the last one's counts and error", function()
	local s = StudSwitch.status(nil, { kind = "disconnected", error = "boom" }, 1)
	s = StudSwitch.status(s, { kind = "firstDiff", counts = some, accepted = false }, 2)
	s = StudSwitch.status(s, { kind = "connecting", nonce = "n-2" }, 3)
	eq(s.LastError, "", "error cleared")
	eq(s.FirstDiffAdd, -1, "counts cleared")
	eq(s.FirstDiffAccepted, false, "accepted cleared")
end)

case("a disconnect with an error records it; a plain one goes idle", function()
	local s = StudSwitch.status(nil, { kind = "connected", project = "p", address = "a" }, 1)
	local failed = StudSwitch.status(s, { kind = "disconnected", error = "Aborted Rojo sync operation" }, 2)
	eq(failed.State, "error", "state")
	eq(failed.Connected, false, "connected")
	eq(failed.LastError, "Aborted Rojo sync operation", "error")
	local plain = StudSwitch.status(s, { kind = "disconnected" }, 2)
	eq(plain.State, "idle", "state")
	eq(plain.LastError, "", "no error")
end)

case("a refused marker records why and takes its own nonce, or keeps the last one when it has none", function()
	local s = StudSwitch.status(nil, { kind = "connecting", nonce = "n-1" }, 1)
	local own = StudSwitch.status(s, { kind = "refused", error = "Port must be ...", nonce = "n-2" }, 2)
	eq(own.State, "error", "state")
	eq(own.LastError, "Port must be ...", "error")
	eq(own.Nonce, "n-2", "own nonce")
	eq(StudSwitch.status(s, { kind = "refused", error = "x" }, 2).Nonce, "n-1", "no nonce")
	eq(StudSwitch.status(s, { kind = "refused", error = "x", nonce = 5 }, 2).Nonce, "n-1", "odd nonce")
end)

case("status does not change the table it was given", function()
	local s = StudSwitch.status(nil, { kind = "heartbeat" }, 1)
	StudSwitch.status(s, { kind = "connecting", nonce = "n" }, 2)
	eq(s.State, "idle", "state")
end)

case("an unknown event is an error", function()
	local ok = pcall(StudSwitch.status, nil, { kind = "jump" }, 1)
	eq(ok, false, "ok")
end)

if failures > 0 then
	error(string.format("%d StudSwitch case(s) failed", failures))
end
print("StudSwitch: all cases passed")
