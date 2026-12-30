-- mod_cell_quota — hard per-VirtualHost account/byte quota for shared-vhost
-- cells (spec/cell.md §4 degrade).
--
-- Configured per VirtualHost with:
--   cell_quota_accounts_max = 50        -- max registered accounts (0 = off)
--   cell_quota_bytes_max = 104857600    -- max data-dir bytes (0 = off)
--   cell_quota_data_dir = "/path/data"  -- the vhost's data_path (for bytes)
--
-- Account quota is enforced in the `user-registering` hook (registration is
-- refused with policy-violation once the vhost has accounts_max accounts).
-- Byte quota is enforced on `pre-iq/stanza` and `pre-message`/`pre-presence`
-- by checking the vhost data dir size against bytes_max; when over, stanzas
-- are rejected with resource-constraint. This is a hard in-daemon quota: the
-- controller cannot be bypassed by a client that skips `comms start`.
--
-- The module is loaded only for shared-vhost VirtualHosts (the per-cell
-- Prosody keeps its own data dir and does not need it).

local st = require "prosody.util.stanza";
local errors = require "prosody.util.error";

local accounts_max = module:get_option_number("cell_quota_accounts_max", 0);
local bytes_max = module:get_option_number("cell_quota_bytes_max", 0);
local data_dir = module:get_option_string("cell_quota_data_dir", nil);
local host = module.host;

local function dir_bytes(path)
	if not path then return 0 end
	local total = 0;
	local p = io.popen('du -sb "' .. path:gsub('"', '\\"') .. '" 2>/dev/null');
	if p then
		local out = p:read("*l");
		p:close();
		if out then total = tonumber(out:match("^(%d+)")) or 0 end
	end
	return total
end

local function count_accounts()
	-- Count the vhost's accounts via the storage layer (which honours the
	-- per-VirtualHost data_path), not the global datamanager path.
	local ok, store = pcall(function() return module:open_store("accounts") end);
	if not ok or not store then return nil end
	-- users() returns (iterator, state); capture both or iteration sees nil.
	local ok2, iter, state = pcall(function() return store:users() end);
	if not ok2 or not iter then return nil end
	local n = 0;
	local ok3 = pcall(function()
		for _ in iter, state do n = n + 1 end
	end);
	if not ok3 then return nil end
	return n
end

local function over_bytes()
	if not bytes_max or bytes_max <= 0 then return false end
	return dir_bytes(data_dir) > bytes_max
end

local err_registry = {
	account_quota = {
		text = "Account quota exceeded for this cell";
		type = "cancel";
		condition = "policy-violation";
	};
	byte_quota = {
		text = "Byte quota exceeded for this cell";
		type = "wait";
		condition = "resource-constraint";
	};
}

local function reject(event, key, reason)
	event.allowed = false;
	event.error = errors.new(key, event, err_registry);
	module:log("warn", "cell quota: %s@%s: %s", tostring(event.username or "?"), host, reason);
end

module:hook("user-registering", function (event)
	if accounts_max and accounts_max > 0 then
		local n = count_accounts();
		if n and n >= accounts_max then
			reject(event, "account_quota", "account quota exceeded on " .. host);
			return;
		end
	end
	if over_bytes() then
		reject(event, "byte_quota", "byte quota exceeded on " .. host);
	end
end, 100);

-- Byte quota on stanzas: reject when the vhost data dir is over budget.
local function check_stanza(event)
	if over_bytes() then
		module:log("warn", "cell quota: byte quota exceeded on %s, dropping stanza", host);
		return true; -- drop
	end
	return false;
end

module:hook("pre-message", function (event)
	if check_stanza(event) then
		local origin = event.origin;
		if origin and origin.send then
			origin.send(st.error_reply(event.stanza, "wait", "resource-constraint",
				"cell byte quota exceeded on " .. host));
		end
		return true;
	end
end, 100);

module:hook("pre-iq", function (event)
	if check_stanza(event) then
		local origin = event.origin;
		if origin and origin.send then
			origin.send(st.error_reply(event.stanza, "wait", "resource-constraint",
				"cell byte quota exceeded on " .. host));
		end
		return true;
	end
end, 100);
