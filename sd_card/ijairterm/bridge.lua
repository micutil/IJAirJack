-- IJAirJack: FlashAir Resident Serial <-> SharedMemory Bridge + MicJack-FA
-- Runs automatically at boot via SD_WLAN/CONFIG: LUA_RUN_SCRIPT=/ijairterm/bridge.lua
-- Requires IFMODE=1 in SD_WLAN/CONFIG.
--
-- Shared Memory Layout (400 bytes total, fits in 512B W-03/W-04):
--   0..3   (4B): Magic "IJAT"
--   4      (1B): rx_w (0..255) - written by bridge.lua
--   5      (1B): tx_r (0..127) - updated by bridge.lua
--   6      (1B): tx_w (0..127) - written by send.lua
--   7      (1B): hb   (0..255) - heartbeat counter
--   8..15  (8B): reserved
--   16..271  (256B): RX ring buffer (IchigoJam OUT -> Browser)
--   272..399 (128B): TX ring buffer (Browser -> IchigoJam IN)

local MAGIC = "IJAT"
local ADDR_RX_W = 4
local ADDR_TX_R = 5
local ADDR_TX_W = 6
local ADDR_HB   = 7
local ADDR_RX_BUF = 16
local RX_SIZE     = 256
local ADDR_TX_BUF = 272
local TX_SIZE     = 128

local function read_baud()
  local f = io.open("/ijairterm/baud.txt", "r")
  if f then
    local s = f:read("*a")
    f:close()
    local n = tonumber(s and string.match(s, "%d+"))
    if n and n >= 1200 and n <= 230400 then
      return n
    end
  end
  return 9600
end

local function u8_read(addr)
  local s = fa.sharedmemory("read", addr, 1)
  if s and #s == 1 then
    return string.byte(s, 1)
  end
  return 0
end

local function u8_write(addr, val)
  fa.sharedmemory("write", addr, 1, string.char(val % 256))
end

local function trim(s)
  return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

local function sanitize_name(name, default_ext)
  name = trim(name)
  name = string.gsub(name, "%.%.", "")
  name = string.gsub(name, "[/\\]", "")
  if name == "" then return nil end
  if default_ext and not string.find(name, "%.") then
    name = name .. default_ext
  end
  return name
end

local function read_cfg_map()
  local map = {}
  local f = io.open("/SD_WLAN/CONFIG", "r")
  if f then
    for line in f:lines() do
      local k, v = string.match(line, "^([A-Za-z0-9_]+)=(.*)$")
      if k then
        map[k] = string.gsub(v, "[\r\n]+$", "")
      end
    end
    f:close()
  end
  return map
end

-- Initialize shared memory header
fa.sharedmemory("write", 0, 16, MAGIC .. string.rep("\0", 12))
fa.sharedmemory("write", ADDR_RX_BUF, RX_SIZE, string.rep("\0", RX_SIZE))
fa.sharedmemory("write", ADDR_TX_BUF, TX_SIZE, string.rep("\0", TX_SIZE))

local baud = read_baud()
if baud ~= 115200 then
  fa.serial("init", 115200)
  sleep(500)
  fa.serial("write", 10)
  sleep(30)
  local cmd = "BPS " .. tostring(baud) .. "\n"
  for i = 1, #cmd do
    fa.serial("write", string.byte(cmd, i))
    sleep(10)
  end
  sleep(50)
end
fa.serial("init", baud)
sleep(100)
for i = 1, 16 do
  fa.serial("write", 8)
  sleep(3)
end
sleep(30)
for i = 1, 256 do
  if fa.serial("read") == nil then break end
end

local rx_w = 0
local tx_r = 0
local hb = 0
local idle_loops = 0

-- MicJack-FA state
local mj_chars = {}
local mj_lc_skip = 0
local mj_saving = false
local mj_save_started = false
local mj_save_name = ""
local mj_save_buf = {}
local mj_home_url = ""
local mj_last_url = ""
local mj_pct = "application/x-www-form-urlencoded"

local function read_proxy()
  local f = io.open("/ijairterm/proxy.txt", "r")
  if f then
    local s = trim(f:read("*a") or "")
    f:close()
    if s ~= "" then return s end
  end
  return ""
end

local mj_proxy = read_proxy()

local function url_encode(str)
  return (string.gsub(tostring(str or ""), "([^%w%-_%.~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function push_rx_byte(b)
  fa.sharedmemory("write", ADDR_RX_BUF + rx_w, 1, string.char(b))
  rx_w = (rx_w + 1) % RX_SIZE
  u8_write(ADDR_RX_W, rx_w)
end

local mj_rx_queue = {}

local function drain_rx_only()
  local chunks = {}
  for i = 1, 256 do
    local b = fa.serial("read")
    if b == nil then break end
    chunks[i] = string.char(b)
  end
  if #chunks > 0 then
    local data = table.concat(chunks)
    local n = #data
    local first = math.min(n, RX_SIZE - rx_w)
    fa.sharedmemory("write", ADDR_RX_BUF + rx_w, first, string.sub(data, 1, first))
    if n > first then
      fa.sharedmemory("write", ADDR_RX_BUF, n - first, string.sub(data, first + 1))
    end
    rx_w = (rx_w + n) % RX_SIZE
    u8_write(ADDR_RX_W, rx_w)
    mj_rx_queue[#mj_rx_queue + 1] = data
    return data
  end
  return nil
end

local function uart_send_str(s, char_delay_ms, nl_delay_ms)
  local cd = char_delay_ms or 6
  local nd = nl_delay_ms or 28
  for i = 1, #s do
    local c = string.byte(s, i)
    fa.serial("write", c)
    local loops = (c == 10 or c == 13) and math.max(1, math.floor(nd / 2)) or math.max(1, math.floor(cd / 2))
    for w = 1, loops do
      drain_rx_only()
      sleep(2)
    end
  end
end

local function push_rx_str(s)
  local n = #s
  if n == 0 then return end
  local pos = 1
  while pos <= n do
    local chunk_len = math.min(n - pos + 1, RX_SIZE - rx_w)
    fa.sharedmemory("write", ADDR_RX_BUF + rx_w, chunk_len, string.sub(s, pos, pos + chunk_len - 1))
    rx_w = (rx_w + chunk_len) % RX_SIZE
    pos = pos + chunk_len
  end
  u8_write(ADDR_RX_W, rx_w)
end

local function mj_reply_comment(msg)
  local line = "'" .. tostring(msg) .. "\n"
  push_rx_str(line)
  uart_send_str(line, 6, 28)
end

local function mj_reply_raw(text)
  local norm = string.gsub(text or "", "\r\n", "\n")
  norm = string.gsub(norm, "\r", "\n")
  uart_send_str(norm, 10, 95)
  if string.sub(norm, -1) ~= "\n" then
    uart_send_str("\n", 10, 95)
  end
end

local function normalize_url(u)
  u = trim(u)
  if u == "" then return "" end
  if not string.match(u, "^https?://") then
    u = "http://" .. u
  end
  return u
end

local function mj_do_http(url, method, body)
  url = normalize_url(url)
  if url == "" then
    mj_reply_comment("ERR: NO URL")
    return
  end
  if string.sub(url, 1, 8) == "https://" then
    mj_proxy = read_proxy()
    if mj_proxy == "" then
      mj_reply_comment("ERR: SET MJ PROXY <IP:PORT> FOR HTTPS")
      return
    end
    url = "http://" .. mj_proxy .. "/proxy?url=" .. url_encode(url)
  end
  mj_last_url = url
  local http_fn = fa.request or fa.http
  if not http_fn then
    mj_reply_comment("ERR: fa.request UNAVAILABLE")
    return
  end
  local req = { url = url, method = method or "GET" }
  if method == "POST" then
    req.body = body or ""
    req.headers = { ["Content-Type"] = mj_pct, ["Content-Length"] = tostring(#(body or "")) }
  end
  local ok, res, code, hdr = pcall(http_fn, req)
  if not ok then
    mj_reply_comment("ERR: HTTP " .. tostring(res))
    return
  end
  if not res then
    mj_reply_comment("ERR: HTTP CODE " .. tostring(code))
    return
  end
  if type(code) == "number" and code >= 400 then
    mj_reply_comment("ERR: HTTP " .. tostring(code))
    return
  end
  local out = string.gsub(tostring(res), "\r\n", "\n")
  out = string.gsub(out, "^OK\n", "")
  out = string.gsub(out, "\nOK\n?$", "\n")
  mj_reply_raw(out)
  mj_reply_comment("DONE")
end

local function mj_handle_command(line)
  local cmd = trim(line)
  -- Strip leading single quote if echoed from comment, or MJ / TJ / FP prefix
  local arg = string.match(cmd, "^[Mm][Jj]%s+(.+)$")
           or string.match(cmd, "^[Tt][Jj]%s+(.+)$")
           or string.match(cmd, "^[Ff][Pp]%s+(.+)$")
  if not arg then return end
  -- Wait briefly so IchigoJam's trailing "OK\n" finishes draining before our reply
  for w = 1, 10 do
    drain_rx_only()
    sleep(2)
  end
  mj_chars = {}
  arg = trim(arg)
  local up = string.upper(arg)

  if up == "VER" then
    mj_reply_comment("1.2.0-IJAirJack")
  elseif up == "MJVER" then
    mj_reply_comment("IJAirJack 1.0 (MicJack-FA)")
  elseif up == "SSID" then
    local cfg = read_cfg_map()
    mj_reply_comment(cfg.APPSSID or "")
  elseif up == "APS" then
    local cfg = read_cfg_map()
    mj_reply_comment("MODE:" .. (cfg.APPMODE or "?") .. " SSID:" .. (cfg.APPSSID or ""))
  elseif up == "LIP" then
    local cfg = read_cfg_map()
    local host = (cfg.APPNAME and cfg.APPNAME ~= "") and (cfg.APPNAME .. ".local") or "ijairterm.local"
    mj_reply_comment("HOST:" .. host .. " (AP:192.168.0.1)")
  elseif up == "MAC" or up == "MACADDR" then
    local mac = "N/A"
    if fa.ReadStatusReg then
      local ok, st = pcall(fa.ReadStatusReg)
      if ok and type(st) == "string" and #st >= 12 then
        mac = string.sub(st, 1, 12)
      end
    end
    mj_reply_comment("MAC:" .. mac)
  elseif up == "FILES" or up == "DIR" or up == "SDDIR" or up == "SDFILES" then
    local count = 0
    for fname in lfs.dir("/bas") do
      if fname ~= "." and fname ~= ".." and string.sub(fname, 1, 2) ~= "._" then
        local attr = lfs.attributes("/bas/" .. fname)
        if attr and attr.mode == "file" then
          mj_reply_comment(fname .. " (" .. tostring(attr.size or 0) .. "B)")
          count = count + 1
        end
      end
    end
    if count == 0 then mj_reply_comment("(EMPTY)") end
  elseif string.match(up, "^SD?SAVE%s+") or string.match(up, "^SAVE%s+") then
    local raw_name = string.match(arg, "^[Ss][Dd]?[Ss][Aa][Vv][Ee]%s+(.+)$")
                  or string.match(arg, "^[Ss][Aa][Vv][Ee]%s+(.+)$")
    local name = sanitize_name(raw_name, ".bas")
    if not name then
      mj_reply_comment("ERR: BAD NAME")
      return
    end
    mj_saving = true
    mj_save_started = false
    mj_save_name = name
    mj_save_buf = {}
    uart_send_str("LIST\n", 8, 30)
  elseif string.match(up, "^SD?LOAD%s+") or string.match(up, "^LOAD%s+") then
    local raw_name = string.match(arg, "^[Ss][Dd]?[Ll][Oo][Aa][Dd]%s+(.+)$")
                  or string.match(arg, "^[Ll][Oo][Aa][Dd]%s+(.+)$")
    local name = sanitize_name(raw_name, ".bas")
    local f = name and io.open("/bas/" .. name, "r")
    if not f then
      mj_reply_comment("ERR: NOT FOUND " .. tostring(name))
      return
    end
    local content = f:read("*a") or ""
    f:close()
    uart_send_str("NEW\n", 8, 180)
    mj_reply_raw(content)
    mj_reply_comment("DONE")
  elseif string.match(up, "^SD?DEL%s+") or string.match(up, "^SD?DELETE%s+") or string.match(up, "^DELETE%s+") then
    local raw_name = string.match(arg, "^%S+%s+(.+)$")
    local name = sanitize_name(raw_name, ".bas")
    if name and os.remove("/bas/" .. name) then
      mj_reply_comment("DELETED " .. name)
    else
      mj_reply_comment("ERR: DELETE FAIL")
    end
  elseif string.match(up, "^SDWRITE%s+") then
    local fname, txt = string.match(arg, "^[Ss][Dd][Ww][Rr][Ii][Tt][Ee]%s+(%S+)%s+(.+)$")
    local name = sanitize_name(fname, nil)
    if not name then
      mj_reply_comment("ERR: BAD NAME")
      return
    end
    local f = io.open("/bas/" .. name, "a")
    if f then
      f:write(txt .. "\n")
      f:close()
      mj_reply_comment("WROTE " .. name)
    else
      mj_reply_comment("ERR: WRITE FAIL")
    end
  elseif string.match(up, "^SDREAD%s+") then
    local fname = string.match(arg, "^[Ss][Dd][Rr][Ee][Aa][Dd]%s+(%S+)$")
    local name = sanitize_name(fname, nil)
    local f = name and io.open("/bas/" .. name, "r")
    if not f then
      mj_reply_comment("ERR: NOT FOUND")
      return
    end
    for ln in f:lines() do
      mj_reply_comment(ln)
    end
    f:close()
  elseif up == "GETHOME" then
    mj_do_http(mj_home_url, "GET")
  elseif string.match(up, "^GETHOME%s+") then
    mj_home_url = trim(string.sub(arg, 9))
    mj_reply_comment("HOME:" .. mj_home_url)
  elseif up == "GETLAST" then
    mj_do_http(mj_last_url, "GET")
  elseif up == "PROXY" then
    mj_reply_comment("PROXY:" .. (mj_proxy ~= "" and mj_proxy or "OFF"))
  elseif string.match(up, "^PROXY%s+") then
    local p = trim(string.sub(arg, 7))
    if string.upper(p) == "OFF" or string.upper(p) == "NONE" then p = "" end
    mj_proxy = p
    local f = io.open("/ijairterm/proxy.txt", "w")
    if f then f:write(p .. "\n"); f:close() end
    mj_reply_comment("PROXY:" .. (p ~= "" and p or "OFF"))
  elseif string.match(up, "^GETS%s+") then
    local u = trim(string.sub(arg, 6))
    if not string.match(u, "^https?://") then u = "https://" .. u end
    mj_do_http(u, "GET")
  elseif string.match(up, "^GKP%s+") then
    local pid = trim(string.sub(arg, 5))
    mj_proxy = read_proxy()
    if mj_proxy == "" then
      mj_reply_comment("ERR: SET MJ PROXY <IP:PORT>")
      return
    end
    mj_do_http("http://" .. mj_proxy .. "/gkp?id=" .. url_encode(pid), "GET")
  elseif string.match(up, "^GET%s+") then
    mj_do_http(string.sub(arg, 5), "GET")
  elseif string.match(up, "^PCT%s+") then
    mj_pct = trim(string.sub(arg, 5))
    mj_reply_comment("PCT:" .. mj_pct)
  elseif string.match(up, "^POST%s+") then
    local u, b = string.match(arg, "^[Pp][Oo][Ss][Tt]%s+(%S+)%s*(.*)$")
    mj_do_http(u, "POST", b)
  elseif up == "TIME" or up == "GETRTC" then
    local http_fn = fa.request or fa.http
    if http_fn then
      local ok, res, code, hdr = pcall(http_fn, { url = "http://neverssl.com/", method = "HEAD" })
      local date_str = nil
      if ok and type(hdr) == "table" then
        for hk, hv in pairs(hdr) do
          if string.lower(tostring(hk)) == "date" then
            date_str = tostring(hv)
            break
          end
        end
      elseif ok and type(hdr) == "string" then
        date_str = string.match(hdr, "[Dd]ate:%s*([^\r\n]+)")
      end
      if date_str then
        -- Parse e.g. "Mon, 28 Dec 2026 13:06:38 GMT"
        local d, mon_s, y, hh, mm, ss = string.match(date_str, "(%d+)%s+(%a+)%s+(%d+)%s+(%d+):(%d+):(%d+)")
        local mons = {Jan=1,Feb=2,Mar=3,Apr=4,May=5,Jun=6,Jul=7,Aug=8,Sep=9,Oct=10,Nov=11,Dec=12}
        local mon = mons[mon_s]
        if d and mon and y then
          local day = tonumber(d)
          local month = mon
          local year = tonumber(y)
          local hour = tonumber(hh) + 9
          if hour >= 24 then
            hour = hour - 24
            day = day + 1
            local mdays = {31, (year%4==0 and (year%100~=0 or year%400==0)) and 29 or 28, 31,30,31,30,31,31,30,31,30,31}
            if day > mdays[month] then
              day = 1
              month = month + 1
              if month > 12 then month = 1; year = year + 1 end
            end
          end
          mj_reply_comment(string.format("%04d-%02d-%02d %02d:%02d:%02d JST", year, month, day, hour, tonumber(mm), tonumber(ss)))
          return
        end
        mj_reply_comment(date_str)
        return
      end
    end
    mj_reply_comment("ERR: TIME UNAVAILABLE")
  else
    mj_reply_comment("ERR: UNKNOWN MJ CMD")
  end
end

local function feed_mj_byte(b)
  if mj_lc_skip > 0 then
    mj_lc_skip = mj_lc_skip - 1
    return
  end
  if b == 0x15 then
    mj_lc_skip = 2
    mj_chars = {}
    return
  end
  if b == 13 or b == 10 then
    if #mj_chars > 0 then
      local line = table.concat(mj_chars)
      mj_chars = {}
      if mj_saving then
        local t = trim(line)
        if not mj_save_started then
          if string.upper(t) == "LIST" then
            mj_save_started = true
          elseif string.match(t, "^%d+%s+") then
            mj_save_started = true
            mj_save_buf[#mj_save_buf + 1] = line
          end
        else
          if t == "OK" then
            mj_saving = false
            mj_save_started = false
            local body = table.concat(mj_save_buf, "\n") .. "\n"
            local f = io.open("/bas/" .. mj_save_name, "w")
            if f then
              f:write(body)
              f:close()
              mj_reply_comment("SAVED " .. mj_save_name .. " (" .. #body .. "B)")
            else
              mj_reply_comment("ERR: SAVE FAIL")
            end
          else
            mj_save_buf[#mj_save_buf + 1] = line
          end
        end
      else
        local t = trim(line)
        local c1 = string.byte(t, 1)
        if c1 == 77 or c1 == 109 or c1 == 84 or c1 == 116 or c1 == 70 or c1 == 102 then
          if string.match(t, "^[Mm][Jj]%s+") or string.match(t, "^[Tt][Jj]%s+") or string.match(t, "^[Ff][Pp]%s+") then
            mj_handle_command(t)
          end
        end
      end
    end
    return
  end
  if b >= 32 and #mj_chars < 240 then
    mj_chars[#mj_chars + 1] = string.char(b)
  elseif b < 32 then
    mj_chars = {}
  end
end

local function flush_mj_rx()
  while #mj_rx_queue > 0 do
    local q = mj_rx_queue
    mj_rx_queue = {}
    for i = 1, #q do
      local chunk = q[i]
      if chunk then
        for j = 1, #chunk do
          feed_mj_byte(string.byte(chunk, j))
        end
      end
    end
  end
end

while true do
  local did_work = false

  -- 1. Drain UART RX -> RX ring buffer & feed MicJack-FA line parser
  local rx_data = drain_rx_only()
  if rx_data or #mj_rx_queue > 0 then
    did_work = true
    flush_mj_rx()
  end

  -- 2. Drain TX ring buffer -> UART TX
  local tx_w = u8_read(ADDR_TX_W) % TX_SIZE
  if tx_r ~= tx_w then
    did_work = true
    local count = (tx_w > tx_r) and (tx_w - tx_r) or (TX_SIZE - tx_r)
    if count > 32 then count = 32 end
    local chunk = fa.sharedmemory("read", ADDR_TX_BUF + tx_r, count)
    if chunk and #chunk > 0 then
      for i = 1, #chunk do
        local c = string.byte(chunk, i)
        fa.serial("write", c)
        local loops = (c == 10 or c == 13) and 15 or 4
        for w = 1, loops do
          drain_rx_only()
          sleep(2)
        end
      end
      tx_r = (tx_r + #chunk) % TX_SIZE
      u8_write(ADDR_TX_R, tx_r)
      flush_mj_rx()
    end
  end

  if did_work then
    idle_loops = 0
  else
    idle_loops = idle_loops + 1
    if idle_loops % 50 == 0 then
      hb = (hb + 1) % 256
      u8_write(ADDR_HB, hb)
    end
    if idle_loops % 400 == 0 then
      collectgarbage()
    end
    sleep(5)
  end
end
