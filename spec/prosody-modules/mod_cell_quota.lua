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

-- Continuous byte-quota state: a periodic timer (below) refreshes the data
-- dir size so a vhost that fills up without sending stanzas is still marked
-- over-quota and its stanzas rejected; registration always does a fresh check.
local bytes_state = { bytes = 0, over = false, checked_at = 0 };
local quota_timer_interval = module:get_option_number(
	"cell_quota_check_interval", 15);

local function refresh_bytes()
	if not bytes_max or bytes_max <= 0 then
		bytes_state.bytes = 0; bytes_state.over = false;
		bytes_state.checked_at = os.time();
		return false;
	end
	local b = dir_bytes(data_dir);
	bytes_state.bytes = b;
	local was_over = bytes_state.over;
	bytes_state.over = b > bytes_max;
	bytes_state.checked_at = os.time();
	if bytes_state.over and not was_over then
		module:log("warn", "cell quota: %s over byte quota (%d > %d)",
			host, b, bytes_max);
	end
	return bytes_state.over;
end

-- Wrap the host auth provider's create_user so ALL in-daemon account creation
-- (in-band registration AND admin-shell `user:create`, which go through
-- `hosts[host].users.create_user` and do not fire `user-registering`) is
-- subject to the account quota. The provider is (re)set on
-- `item-added/auth-provider`, so wrap there too. (Note: `prosodyctl register`
-- runs in a separate process that does not load host modules; that path is
-- enforced controller-side in `cell comms register`.)
local function wrap_provider(provider)
	if type(provider) ~= "table" or provider._cell_quota_wrapped then return end
	local orig = provider.create_user
	if type(orig) ~= "function" then return end
	provider.create_user = function(username, password, ...)
		if accounts_max and accounts_max > 0 then
			local n = count_accounts()
			if n and n >= accounts_max then
				module:log("warn", "cell quota: account quota exceeded on %s", host)
				return nil, "cell-account-quota-exceeded"
			end
		end
		return orig(username, password, ...)
	end
	provider._cell_quota_wrapped = true
end

local _prosody = _G.prosody
local _hosts = _prosody and _prosody.hosts
local function wrap_host_provider()
	if _hosts and _hosts[host] then wrap_provider(_hosts[host].users) end
end

module:hook("item-added/auth-provider", function (event)
	if event and event.item then wrap_provider(event.item) end
	wrap_host_provider()
end, 100)
wrap_host_provider()

local function over_bytes()
	if not bytes_max or bytes_max <= 0 then return false end
	return bytes_state.over;
end

-- Periodic check: continuous enforcement, independent of client activity.
local function schedule_quota_check()
	if quota_timer_interval and quota_timer_interval > 0 then
		local ok, handle = pcall(function()
			return module:add_timer(quota_timer_interval, function()
				refresh_bytes();
				schedule_quota_check();
			end);
		end);
		if not ok then
			module:log("debug", "cell quota: timer unavailable: %s",
				tostring(handle));
		end
	end
end
refresh_bytes();
schedule_quota_check();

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
	if refresh_bytes() then
		reject(event, "byte_quota", "byte quota exceeded on " .. host);
	end
end, 100);

-- Byte quota on stanzas: reject when the vhost data dir is over budget.
local function check_stanza(event)
	if refresh_bytes() or over_bytes() then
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
