-- One column per party member, one row per objective.
-- Your log is read locally. Other columns arrive as addon messages from party
-- members running this addon. Members without it use the game's party-progress
-- tooltip. Nothing is written to chat.

local PREFIX = "PartyQuests"
local US = "\31"
local BUILD = (type(GetBuildInfo) == "function" and select(4, GetBuildInfo())) or 16001
local FOREVER = BUILD >= 16000 and BUILD < 20000
-- One table, not a local each. This client's Lua stops loading a file at 200 locals.
local UI = {
  white = "Interface\\Buttons\\WHITE8x8",
  body = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF",
  display = "Fonts\\MORPHEUS.TTF",
  titleH = 28,
  headH = 36,
  footH = 18,
  labelW = 210,
  levelW = 36,
  levelX = 6,
  itemSize = 16,
  itemGap = 2,
  colW = 64,
  minW = 220,
  minH = 120,
  maxW = 1400,
  maxH = 1000,
  maxCols = 5,
  maxQuests = 40,
  maxObjectives = 15,
}
UI.nameX = UI.levelX + UI.levelW + 8
UI.objX = UI.nameX + 16

local C = {
  bg = { 0.055, 0.050, 0.045, 0.94 },
  panel = { 0.085, 0.077, 0.068, 0.97 },
  row = { 0.115, 0.105, 0.090, 1 },
  rowAlt = { 0.098, 0.088, 0.074, 1 },
  quest = { 0.168, 0.128, 0.062, 1 },
  rowHi = { 0.210, 0.165, 0.085, 1 },
  border = { 0.420, 0.330, 0.150, 0.95 },
  gold = { 0.851, 0.643, 0.255, 1 },
  goldDim = { 0.620, 0.500, 0.280, 1 },
  text = { 0.910, 0.863, 0.753, 1 },
  muted = { 0.635, 0.573, 0.478, 1 },
  dim = { 0.478, 0.435, 0.361, 1 },
  good = { 0.435, 0.827, 0.478, 1 },
  bad = { 0.770, 0.300, 0.220, 1 },
  xp = { 0.36, 0.58, 0.86, 1 },
  xpBg = { 0.16, 0.14, 0.12, 1 },
}

local DEFAULTS = {
  point = "TOPRIGHT",
  relPoint = "TOPRIGHT",
  x = -24,
  y = -220,
  width = 314,
  height = 280,
  locked = false,
  shown = true,
  onlyShared = false,
  hideFinished = false,
  hideBlizzard = false,
  groupByZone = false,
  untrackedOpen = true,
  opacity = 100,
}

local db
local members = {}
local rows = {}
local lastPayload = ""
local queue, qPos = {}, 1
local pendingQueue
local pumping = false
local sentQuest = {}
local baselineReady = false
local sendScheduled, forceNext = false, false
local refreshScheduled = false
local secureDirty = false
local helloScheduled = false
local lastGroupSize = 0
local playerLevelOverride
local progressTick = 0
local questHot = {}
local objectiveHot = {}
local seenObj = {}
local seenReady = {}
local sortMode
local sortRank
local SyncSortButtons
local timerSlots = {}
local timerAccum = 0

local frame, scroll, content, header, footer, options, grip
local Refresh, ScheduleRefresh, ScheduleSend

local function After(seconds, fn)
  if C_Timer and C_Timer.After then
    C_Timer.After(seconds, fn)
  else
    fn()
  end
end

local function InitDB()
  if type(PartyQuestsDB) ~= "table" then PartyQuestsDB = {} end
  db = PartyQuestsDB
  for key, value in pairs(DEFAULTS) do
    if db[key] == nil then db[key] = value end
  end
  if type(db.x) ~= "number" then db.x = DEFAULTS.x end
  if type(db.y) ~= "number" then db.y = DEFAULTS.y end
  if type(db.point) ~= "string" then db.point = DEFAULTS.point end
  if type(db.relPoint) ~= "string" then db.relPoint = DEFAULTS.relPoint end
  if type(db.width) ~= "number" or db.width < UI.minW or db.width > UI.maxW then db.width = DEFAULTS.width end
  if type(db.height) ~= "number" or db.height < UI.minH or db.height > UI.maxH then db.height = DEFAULTS.height end
  if type(db.opacity) ~= "number" or db.opacity < 20 or db.opacity > 100 then db.opacity = DEFAULTS.opacity end
  if type(db.zonesCollapsed) ~= "table" then db.zonesCollapsed = {} end
end

local function Font(fs, size, color, display)
  if not fs then return end
  local path = display and UI.display or UI.body
  local ok = fs:SetFont(path, size, "")
  if not ok then fs:SetFont(UI.body, size, "") end
  local c = color or C.text
  fs:SetTextColor(c[1], c[2], c[3], c[4] or 1)
  if fs.SetShadowColor then
    fs:SetShadowColor(0, 0, 0, 0.9)
    fs:SetShadowOffset(1, -1)
  end
end

local function Paint(target, color, border)
  if not target or not target.SetBackdrop then return end
  target:SetBackdrop({ bgFile = UI.white, edgeFile = UI.white, edgeSize = 1 })
  local c = color or C.bg
  target:SetBackdropColor(c[1], c[2], c[3], c[4] or 1)
  local b = border or C.border
  target:SetBackdropBorderColor(b[1], b[2], b[3], b[4] or 1)
end

local function Opacity()
  local n = db and db.opacity
  if type(n) ~= "number" then n = DEFAULTS.opacity end
  if n < 20 then n = 20 end
  if n > 100 then n = 100 end
  return n / 100
end

local function Tint(tex, color)
  if not tex or not color then return end
  tex:SetVertexColor(color[1], color[2], color[3], (color[4] or 1) * Opacity())
end

local function ApplyOpacity()
  if not frame or not frame.SetBackdropColor then return end
  frame:SetBackdropColor(C.bg[1], C.bg[2], C.bg[3], (C.bg[4] or 1) * Opacity())
  frame:SetBackdropBorderColor(C.border[1], C.border[2], C.border[3], (C.border[4] or 1) * Opacity())
end

local function Solid(parent, layer, color)
  local tex = parent:CreateTexture(nil, layer or "BACKGROUND")
  tex:SetTexture(UI.white)
  tex:SetVertexColor(color[1], color[2], color[3], color[4] or 1)
  return tex
end

local function Trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function Clean(text, maxLen)
  if type(text) ~= "string" then return "" end
  text = text:gsub("|H.-|h(.-)|h", "%1")
  text = text:gsub("|c%x%x%x%x%x%x%x%x", "")
  text = text:gsub("|r", "")
  text = text:gsub("|T.-|t", "")
  text = text:gsub("|n", " ")
  text = text:gsub("|", "")
  text = text:gsub("%c", " ")
  text = text:gsub("%s+", " ")
  text = Trim(text)
  if maxLen and #text > maxLen then text = text:sub(1, maxLen) end
  return text
end

local function ObjectiveLabel(text)
  text = Clean(text, 180)
  text = text:gsub("^%d+%s*/%s*%d+%s+", "")
  text = text:gsub("^%d+%%%s+", "")
  text = text:gsub(":%s*%d+%s*/%s*%d+%s*$", "")
  text = text:gsub("%s*%(%s*%d+%s*/%s*%d+%s*%)%s*$", "")
  text = text:gsub("%s*%d+%%%s*$", "")
  text = Trim(text)
  if text == "" then text = "Objective" end
  return text
end

local function WireLabel(text)
  text = ObjectiveLabel(text)
  text = text:gsub("[;/]", " ")
  text = Trim(text)
  if #text > 60 then text = text:sub(1, 60) end
  if text == "" then text = "Objective" end
  return text
end

local function ClampCount(n)
  n = tonumber(n) or 0
  if n < 0 then n = 0 end
  if n > 99999 then n = 99999 end
  return math.floor(n)
end

-- Forever chat and addon messages use "First Surname". UnitName on someone
-- else returns those two words separately; UnitName("player") is already joined.
local function UnitChatName(unit)
  if not UnitName then return nil end
  local name, second = UnitName(unit)
  if not name or name == "" or name == UNKNOWNOBJECT then return nil end
  if second and second ~= "" and not name:find(" ", 1, true) and not name:find("-", 1, true) then
    if FOREVER then return name .. " " .. second end
    return name .. "-" .. second
  end
  return name
end

local function MyKey()
  return UnitChatName("player")
end

local function ShortName(name)
  return (name and name:match("^([^%-]+)")) or name or ""
end

local function Flat(name)
  if type(name) ~= "string" then return "" end
  name = name:lower():gsub("^%s+", ""):gsub("%s+$", "")
  name = name:gsub("%s+", " "):gsub("-", " ")
  return name
end

local function SamePerson(a, b)
  if not a or not b then return false end
  if Flat(a) == Flat(b) then return true end
  if FOREVER then return false end
  local function head(s)
    return (Flat(s):match("^([^ ]+)")) or ""
  end
  if head(a) == "" or head(a) ~= head(b) then return false end
  local aRest = Flat(a):match("^[^ ]+ (.+)$")
  local bRest = Flat(b):match("^[^ ]+ (.+)$")
  if not aRest or not bRest then return true end
  return aRest:gsub("%s+", "") == bRest:gsub("%s+", "")
end

local function IsSelf(sender)
  local me = MyKey()
  return me and sender and SamePerson(sender, me) or false
end

local function GroupChannel()
  if not IsInGroup or not IsInGroup() then return nil end
  if LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
    return "INSTANCE_CHAT"
  end
  if IsInRaid and IsInRaid() then return "RAID" end
  return "PARTY"
end

local function RegisterPrefix()
  if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
    pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
  elseif RegisterAddonMessagePrefix then
    pcall(RegisterAddonMessagePrefix, PREFIX)
  end
end

local THROTTLE = (Enum and Enum.SendAddonMessageResult and Enum.SendAddonMessageResult.AddonMessageThrottle) or 3
local NOT_IN_GROUP = (Enum and Enum.SendAddonMessageResult and Enum.SendAddonMessageResult.NotInGroup) or 5

local function SendRaw(text)
  local channel = GroupChannel()
  if type(text) ~= "string" or text == "" or #text > 255 then return true, "drop" end
  if not channel then return true, NOT_IN_GROUP end
  if C_ChatInfo and C_ChatInfo.SendAddonMessage then
    return pcall(C_ChatInfo.SendAddonMessage, PREFIX, text, channel)
  end
  if SendAddonMessage then
    return pcall(SendAddonMessage, PREFIX, text, channel)
  end
  return false
end

local function Pump()
  pumping = false
  if not GroupChannel() then
    queue, qPos, pendingQueue = {}, 1, nil
    return
  end
  local sent, throttled = 0, false
  while queue[qPos] and sent < 5 do
    local ok, result = SendRaw(queue[qPos])
    if not ok or result == THROTTLE then
      throttled = true
      break
    end
    qPos = qPos + 1
    sent = sent + 1
    if result == NOT_IN_GROUP then
      queue, qPos, pendingQueue = {}, 1, nil
      return
    end
  end
  if queue[qPos] then
    pumping = true
    After(throttled and 0.75 or 0.2, Pump)
    return
  end
  queue, qPos = {}, 1
  if pendingQueue then
    queue, qPos = pendingQueue, 1
    pendingQueue = nil
    pumping = true
    After(0.05, Pump)
  end
end

-- A newer snapshot waits until the one already on the wire finishes.
-- Replacing it mid-send was dropping the closing message, so party columns
-- never left the waiting state.
local function ReplaceQueue(messages)
  if not messages or not messages[1] then return end
  if pumping then
    pendingQueue = messages
    return
  end
  queue, qPos = messages, 1
  pumping = true
  After(0.05, Pump)
end

local function Roster()
  local list, seen = {}, {}
  local function add(unit)
    if not UnitExists(unit) or #list >= UI.maxCols then return end
    local chatName = UnitChatName(unit)
    if not chatName then return end
    if seen[Flat(chatName)] then return end
    seen[Flat(chatName)] = true
    local _, classFile = UnitClass(unit)
    local online = true
    if unit ~= "player" and UnitIsConnected then online = UnitIsConnected(unit) and true or false end
    list[#list + 1] = {
      unit = unit,
      key = chatName,
      short = chatName,
      class = classFile,
      online = online,
    }
  end

  add("player")
  if IsInRaid and IsInRaid() then
    local mySub, n = 1, (GetNumGroupMembers and GetNumGroupMembers()) or 0
    for i = 1, n do
      local _, _, subgroup = GetRaidRosterInfo(i)
      if UnitIsUnit("raid" .. i, "player") then
        mySub = subgroup or 1
        break
      end
    end
    for i = 1, n do
      local _, _, subgroup = GetRaidRosterInfo(i)
      if subgroup == mySub then add("raid" .. i) end
    end
    if #list == 1 then
      for i = 1, n do add("raid" .. i) end
    end
  else
    local n = 0
    if GetNumSubgroupMembers then n = GetNumSubgroupMembers() or 0
    elseif GetNumPartyMembers then n = GetNumPartyMembers() or 0 end
    for i = 1, n do add("party" .. i) end
  end
  return list
end

local function FindMember(person)
  if not person then return nil end
  if person.unit == "player" then return members[MyKey()] end
  if members[person.key] then return members[person.key] end
  for key, data in pairs(members) do
    if SamePerson(key, person.key) or SamePerson(key, person.short) then return data end
  end
end

local function Prune(roster)
  local mine = MyKey()
  local drop = {}
  for key in pairs(members) do
    if key ~= mine and not SamePerson(key, mine) then
      local keep = false
      for i = 1, #roster do
        if SamePerson(key, roster[i].key) or SamePerson(key, roster[i].short) then
          keep = true
          break
        end
      end
      if not keep then drop[#drop + 1] = key end
    end
  end
  for i = 1, #drop do
    members[drop[i]] = nil
  end
end

local function QuestCount(data)
  local n = 0
  for _ in pairs(data.quests) do n = n + 1 end
  return n
end

local function PlainNumber(...)
  local ok, value = pcall(...)
  if not ok or type(value) ~= "number" or value <= 0 then return nil end
  if type(issecretvalue) == "function" then
    local sok, secret = pcall(issecretvalue, value)
    if sok and secret then return nil end
  end
  return value
end

local function LogIndex(questID)
  if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
    return PlainNumber(C_QuestLog.GetLogIndexForQuestID, questID)
  end
  if type(GetQuestLogIndexByID) == "function" then
    return PlainNumber(GetQuestLogIndexByID, questID)
  end
end

-- Seconds left on a timed quest. GetTimeAllowed is the remaining time the
-- quest log counts down, read again whenever the log updates.
local function QuestTime(questID)
  local index = LogIndex(questID)
  local left
  if index and type(GetQuestLogTimeLeft) == "function" then
    left = PlainNumber(GetQuestLogTimeLeft, index)
  end
  if not left and type(GetQuestTimers) == "function" and type(GetQuestIndexForTimer) == "function" and index then
    local ok, timers = pcall(function() return { GetQuestTimers() } end)
    if ok and type(timers) == "table" then
      for i = 1, #timers do
        local qindex = PlainNumber(GetQuestIndexForTimer, i)
        if qindex == index and type(timers[i]) == "number" and timers[i] > 0 then
          left = timers[i]
          break
        end
      end
    end
  end
  if left then return left end
  if C_QuestLog and C_QuestLog.GetTimeAllowed then
    return PlainNumber(C_QuestLog.GetTimeAllowed, questID)
  end
end

local function TimeLeft(quest)
  if not quest or quest.failed or type(quest.timeLeft) ~= "number" or type(quest.timeStamp) ~= "number" then return nil end
  local left = quest.timeLeft - (GetTime() - quest.timeStamp)
  if left < 0 then left = 0 end
  return left
end

local function TimeBucket(quest)
  local left = TimeLeft(quest)
  if not left or left <= 0 then return nil end
  return math.max(1, math.floor(left / 15) * 15)
end

local function FormatClock(seconds)
  seconds = math.floor(seconds + 0.5)
  if seconds < 0 then seconds = 0 end
  local minutes = math.floor(seconds / 60)
  local secs = seconds % 60
  if minutes >= 60 then
    return string.format("%d:%02d:%02d", math.floor(minutes / 60), minutes % 60, secs)
  end
  return string.format("%d:%02d", minutes, secs)
end

local function TimerColor(left)
  if left <= 30 then return C.bad end
  if left <= 120 then return { 1.00, 0.49, 0.24, 1 } end
  return C.gold
end

local function PaintClock(cell, left)
  local color = TimerColor(left)
  cell:SetText(FormatClock(left))
  cell:SetTextColor(color[1], color[2], color[3], color[4] or 1)
end

local function ReadMine()
  local key = MyKey()
  if not key or not C_QuestLog or not C_QuestLog.GetNumQuestLogEntries then return end
  local quests, order = {}, {}
  local n = C_QuestLog.GetNumQuestLogEntries() or 0
  for index = 1, n do
    local info = C_QuestLog.GetInfo(index)
    local questID = info and info.questID
    if info and not info.isHeader and type(questID) == "number" and questID > 0 then
      local world = false
      if C_QuestLog.IsWorldQuest then
        local ok, isWorld = pcall(C_QuestLog.IsWorldQuest, questID)
        world = ok and isWorld and true or false
      end
      if not world and #order < UI.maxQuests then
        local objectives = {}
        local ok, raw = pcall(C_QuestLog.GetQuestObjectives, questID)
        if ok and type(raw) == "table" then
          for i, objective in ipairs(raw) do
            if #objectives >= UI.maxObjectives then break end
            if type(objective) == "table" then
              local text, required, fulfilled, finished, objType
              pcall(function()
                text = objective.text
                required = objective.numRequired
                fulfilled = objective.numFulfilled
                finished = objective.finished
                objType = objective.type
              end)
              local got, need
              if type(text) == "string" then
                got, need = text:match("(%d+)%s*/%s*(%d+)")
                got, need = tonumber(got), tonumber(need)
              end
              if got and need and need > 0 then
                fulfilled, required = got, need
              else
                fulfilled, required = ClampCount(fulfilled), ClampCount(required)
              end
              local done = finished == true or (required > 0 and fulfilled >= required)
              objectives[#objectives + 1] = {
                index = i,
                fulfilled = fulfilled,
                required = required,
                done = done,
                kind = objType == "progressbar" and "p" or "o",
                label = ObjectiveLabel(text),
              }
            end
          end
        end
        local complete = false
        if C_QuestLog.IsComplete then
          local cok, isComplete = pcall(C_QuestLog.IsComplete, questID)
          complete = cok and isComplete and true or false
        end
        if not complete and info.isComplete then complete = true end
        local failed = false
        if C_QuestLog.IsFailed then
          local fok, isFailed = pcall(C_QuestLog.IsFailed, questID)
          failed = fok and isFailed and true or false
        end
        local title = Clean(info.title, 80)
        if title == "" then title = "Quest " .. questID end
        local level
        if C_QuestLog.GetQuestDifficultyLevel then
          local lok, value = pcall(C_QuestLog.GetQuestDifficultyLevel, questID)
          if lok and type(value) == "number" then level = value end
        end
        if type(level) ~= "number" or level <= 0 then
          if type(info.difficultyLevel) == "number" then level = info.difficultyLevel end
          if (type(level) ~= "number" or level <= 0) and type(info.level) == "number" then level = info.level end
        end
        if type(level) == "number" then level = math.floor(level) end
        if type(level) ~= "number" or level <= 0 or level > 255 then level = nil end
        local timeLeft = QuestTime(questID)
        quests[questID] = {
          title = title,
          level = level,
          complete = complete,
          failed = failed,
          objectives = objectives,
          timeLeft = timeLeft,
          timeStamp = timeLeft and GetTime() or nil,
        }
        order[#order + 1] = questID
      end
    end
  end
  members[key] = { quests = quests, order = order, seen = true }
end

local function EncodeQuest(id, quest)
  local messages = {}
  local head = table.concat({ "Q", tostring(id), quest.complete and "1" or "0", Clean(quest.title, 80) }, US) .. US
  local current = head
  local stamped = false
  local function emit(reset)
    if current ~= "" then
      if not stamped then
        local level = quest.level and quest.level > 0 and tostring(quest.level) or nil
        local bucket = TimeBucket(quest)
        if level or bucket then
          local withTime = current .. US .. (level or "0")
          if bucket then withTime = withTime .. US .. tostring(bucket) end
          if #withTime <= 255 then current = withTime end
        end
        stamped = true
      end
      if #current <= 255 then messages[#messages + 1] = current end
    end
    current = reset or ""
  end
  for o = 1, #quest.objectives do
    local obj = quest.objectives[o]
    local piece = string.format(
      "%d/%d/%d/%d/%s/%s;",
      obj.index, obj.fulfilled, obj.required, obj.done and 1 or 0,
      obj.kind == "p" and "p" or "o", WireLabel(obj.label)
    )
    if #current + #piece > 240 then
      emit("A" .. US .. tostring(id) .. US .. piece)
    else
      current = current .. piece
    end
  end
  emit()
  return messages
end

local function QuestWire(id, quest)
  return table.concat(EncodeQuest(id, quest), "\n")
end

local function UnitNumber(fn, unit)
  if type(fn) ~= "function" then return nil end
  local ok, value = pcall(fn, unit)
  if ok and type(value) == "number" then return value end
end

local function PlayerProgress()
  local level = playerLevelOverride
  if type(level) ~= "number" or level <= 0 then
    level = UnitNumber(UnitLevel, "player")
  end
  if type(level) ~= "number" or level < 1 then level = nil end
  local xp = UnitNumber(UnitXP, "player")
  local xpMax = UnitNumber(UnitXPMax, "player")
  local cap
  if type(GetMaxPlayerLevel) == "function" then
    local ok, value = pcall(GetMaxPlayerLevel)
    if ok and type(value) == "number" and value > 0 then cap = value end
  end
  if not cap and type(MAX_PLAYER_LEVEL) == "number" and MAX_PLAYER_LEVEL > 0 then cap = MAX_PLAYER_LEVEL end
  local maxed = level and cap and level >= cap
  local pct
  if maxed then
    pct = 1
  elseif xp and xpMax and xpMax > 0 then
    pct = math.max(0, math.min(1, xp / xpMax))
  end
  return level, pct, maxed and true or false, xp, xpMax
end

local function XPMessage()
  local level, _, maxed, xp, xpMax = PlayerProgress()
  return table.concat({
    "X",
    tostring(level or 0),
    tostring(math.floor(xp or 0)),
    tostring(math.floor(xpMax or 0)),
    maxed and "1" or "0",
  }, US)
end

local lastXPWire
local function SendXP()
  local text = XPMessage()
  if text == lastXPWire or not GroupChannel() then return end
  if pumping then
    queue[#queue + 1] = text
    lastXPWire = text
    return
  end
  local ok = SendRaw(text)
  if ok then lastXPWire = text end
end

local function WithXP(messages)
  if messages and messages[1] then table.insert(messages, 1, XPMessage()) end
  return messages
end

local function EncodeSnapshot(mine)
  local messages = { "B" }
  if mine then
    for i = 1, #mine.order do
      local id = mine.order[i]
      local quest = mine.quests[id]
      if quest then
        local packed = EncodeQuest(id, quest)
        for m = 1, #packed do messages[#messages + 1] = packed[m] end
      end
    end
  end
  messages[#messages + 1] = "D"
  return WithXP(messages)
end

local function EncodeDelta(mine)
  local messages, seen = {}, {}
  for i = 1, #mine.order do
    local id = mine.order[i]
    local quest = mine.quests[id]
    if quest then
      seen[id] = true
      local wire = QuestWire(id, quest)
      if sentQuest[id] ~= wire then
        local packed = EncodeQuest(id, quest)
        for m = 1, #packed do messages[#messages + 1] = packed[m] end
        sentQuest[id] = wire
      end
    end
  end
  local gone = {}
  for id in pairs(sentQuest) do
    if not seen[id] then gone[#gone + 1] = id end
  end
  for i = 1, #gone do
    messages[#messages + 1] = "R" .. US .. tostring(gone[i])
    sentQuest[gone[i]] = nil
  end
  return WithXP(messages)
end

local function SplitFields(text)
  local parts, start = {}, 1
  while true do
    local from, to = text:find(US, start, true)
    if not from then
      parts[#parts + 1] = text:sub(start)
      break
    end
    parts[#parts + 1] = text:sub(start, from - 1)
    start = to + 1
  end
  return parts
end

local function ParseObjectives(blob)
  local list = {}
  if type(blob) ~= "string" or blob == "" then return list end
  for piece in blob:gmatch("[^;]+") do
    if #list >= UI.maxObjectives then break end
    local index, fulfilled, required, done, kind, label =
      piece:match("^(%d+)/(%d+)/(%d+)/([01])/([op])/(.*)$")
    if index then
      label = Clean(label, 60)
      if label == "" then label = "Objective" end
      list[#list + 1] = {
        index = tonumber(index),
        fulfilled = ClampCount(fulfilled),
        required = ClampCount(required),
        done = done == "1",
        kind = kind,
        label = label,
      }
    end
  end
  return list
end

local function EnsureMember(sender)
  local found
  for key, data in pairs(members) do
    if SamePerson(key, sender) then found = data break end
  end
  if found then return found end
  local created = { quests = {}, seen = false }
  members[sender] = created
  return created
end

local function SenderInGroup(sender)
  if UnitInParty and (UnitInParty(sender) or UnitInParty(ShortName(sender))) then return true end
  if UnitInRaid and (UnitInRaid(sender) or UnitInRaid(ShortName(sender))) then return true end
  local roster = Roster()
  for i = 1, #roster do
    if roster[i].unit ~= "player" and (SamePerson(sender, roster[i].key) or SamePerson(sender, roster[i].short)) then
      return true
    end
  end
  return false
end

local shareGate = {}

local function OnAddon(prefix, text, channel, sender)
  if prefix ~= PREFIX or type(text) ~= "string" or type(sender) ~= "string" then return end
  if IsSelf(sender) then return end
  local grouped = channel == "PARTY" or channel == "RAID" or channel == "INSTANCE_CHAT"
  if not grouped and not SenderInGroup(sender) then return end
  if text == "H" then
    ScheduleSend(true)
    SendXP()
    return
  end
  if text:sub(1, 1) == "S" then
    local ask = SplitFields(text)
    local questID = ask[1] == "S" and tonumber(ask[2]) or nil
    local who = ask[3]
    if not questID or type(who) ~= "string" or not SamePerson(who, MyKey()) then return end
    if not (C_QuestLog and C_QuestLog.IsOnQuest) then return end
    local onOK, on = pcall(C_QuestLog.IsOnQuest, questID)
    if not onOK or not on then return end
    if C_QuestLog.IsPushableQuest then
      local pushOK, push = pcall(C_QuestLog.IsPushableQuest, questID)
      if pushOK and not push then return end
    end
    local now = GetTime()
    if shareGate[questID] and now - shareGate[questID] < 8 then return end
    shareGate[questID] = now
    local index
    if C_QuestLog.GetLogIndexForQuestID then
      local indexOK, value = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
      if indexOK and type(value) == "number" and value > 0 then index = value end
    end
    if C_QuestLog.SetSelectedQuest then pcall(C_QuestLog.SetSelectedQuest, questID) end
    if index and SelectQuestLogEntry then pcall(SelectQuestLogEntry, index) end
    if index and type(QuestLogPushQuest) == "function" then pcall(QuestLogPushQuest, index) end
    return
  end
  local member = EnsureMember(sender)
  if text:sub(1, 1) == "X" then
    local xpParts = SplitFields(text)
    if xpParts[1] == "X" then
      local level = tonumber(xpParts[2])
      local xp = tonumber(xpParts[3])
      local xpMax = tonumber(xpParts[4])
      if level and level > 0 and level <= 255 then member.xpLevel = math.floor(level) end
      if xp and xpMax and xp >= 0 and xpMax >= 0 then
        member.xp = math.floor(xp)
        member.xpMax = math.floor(xpMax)
      end
      member.xpMaxed = xpParts[5] == "1"
      ScheduleRefresh()
    end
    return
  end
  if text == "B" then
    member.staging = {}
    return
  end
  if text == "D" then
    local stage = member.staging
    if not stage then return end
    local drop = {}
    for id in pairs(member.quests) do
      if not stage[id] then drop[#drop + 1] = id end
    end
    for i = 1, #drop do member.quests[drop[i]] = nil end
    member.seen = true
    member.staging = nil
    ScheduleRefresh()
    return
  end

  local parts = SplitFields(text)
  local kind, questID = parts[1], tonumber(parts[2])
  if not questID or questID <= 0 or questID > 100000000 then return end
  if kind == "R" then
    member.quests[questID] = nil
    member.seen = true
    ScheduleRefresh()
    return
  end
  if kind ~= "Q" and kind ~= "A" then return end
  member.staging = member.staging or {}
  if kind == "Q" then
    if not member.quests[questID] and QuestCount(member) >= UI.maxQuests then return end
    local title = Clean(parts[4], 80)
    if title == "" then title = "Quest " .. questID end
    local level = tonumber(parts[6])
    if level then level = math.floor(level) end
    if not level or level <= 0 or level > 255 then level = nil end
    local timeLeft = tonumber(parts[7])
    if timeLeft then timeLeft = math.floor(timeLeft) end
    if not timeLeft or timeLeft <= 0 or timeLeft > 86400 then timeLeft = nil end
    member.quests[questID] = {
      title = title,
      level = level,
      complete = parts[3] == "1",
      failed = false,
      objectives = ParseObjectives(parts[5]),
      timeLeft = timeLeft,
      timeStamp = timeLeft and GetTime() or nil,
    }
    member.staging[questID] = true
  elseif member.quests[questID] then
    local quest = member.quests[questID]
    local extra = ParseObjectives(parts[3])
    for i = 1, #extra do
      if #quest.objectives >= UI.maxObjectives then break end
      quest.objectives[#quest.objectives + 1] = extra[i]
    end
    member.staging[questID] = true
  end
  member.seen = true
  ScheduleRefresh()
end

local function ScheduleHello()
  if helloScheduled then return end
  helloScheduled = true
  After(0.8, function()
    helloScheduled = false
    if not GroupChannel() then return end
    SendRaw("H")
    ScheduleSend(true)
  end)
end

function ScheduleSend(force)
  if force then forceNext = true end
  if sendScheduled then return end
  sendScheduled = true
  After(0.35, function()
    sendScheduled = false
    local forceSend = forceNext
    forceNext = false
    if not GroupChannel() then return end
    ReadMine()
    local mine = members[MyKey()]
    if not mine then return end
    if forceSend or not baselineReady then
      sentQuest = {}
      for id, quest in pairs(mine.quests) do
        sentQuest[id] = QuestWire(id, quest)
      end
      baselineReady = true
      ReplaceQueue(EncodeSnapshot(mine))
    else
      ReplaceQueue(EncodeDelta(mine))
    end
  end)
end

local function OnLogChanged()
  ScheduleRefresh()
  ScheduleSend(false)
end

local function OnRoster()
  local size = (GetNumGroupMembers and GetNumGroupMembers()) or 0
  if size > lastGroupSize and size > 1 then ScheduleHello() end
  if size <= 1 then
    lastPayload = ""
    baselineReady = false
    sentQuest = {}
    pendingQueue = nil
  end
  lastGroupSize = size
  ScheduleRefresh()
end

local function MembersOn(questID, roster)
  local count, mine = 0, false
  for i = 1, #roster do
    local person = roster[i]
    local data = FindMember(person)
    local on = data and data.seen and data.quests[questID]
    if not on and person.unit ~= "player" and data and data.tip and data.tip.on and data.tip.on[questID] then
      on = true
    end
    if on then
      count = count + 1
      if person.unit == "player" then mine = true end
    end
  end
  return count, mine
end

local function AnyPeerSeen(roster)
  for i = 1, #roster do
    local person = roster[i]
    if person.unit ~= "player" then
      local data = FindMember(person)
      if data and data.seen then return true end
    end
  end
  return false
end

local function ShouldShow(questID, roster)
  local count, mine = MembersOn(questID, roster)
  if count == 0 then return false end
  if not db.onlyShared or #roster < 2 then return true end
  if not AnyPeerSeen(roster) then return mine end
  return count >= 2
end

local function QuestBy(person, questID)
  local data = FindMember(person)
  if not data or not data.seen then return nil, data end
  return data.quests[questID], data
end

local function ObjectiveAt(quest, index)
  if not quest then return nil end
  for i = 1, #quest.objectives do
    if quest.objectives[i].index == index then return quest.objectives[i] end
  end
end

local function Bump(questID, index)
  progressTick = progressTick + 1
  questHot[questID] = progressTick
  if index == nil then return end
  local bag = objectiveHot[questID]
  if not bag then
    bag = {}
    objectiveHot[questID] = bag
  end
  bag[index] = progressTick
end

-- This client's usage string is:
--   local data = C_TooltipInfo.GetQuestPartyProgress(questID [, omitTitle, ignoreActivePlayer])
-- omitTitle and ignoreActivePlayer are both optional. Passing true, true drops
-- the quest title and the local player, leaving each other member's name and
-- then that person's objective lines.
local function Secret(value)
  if value == nil or type(issecretvalue) ~= "function" then return false end
  local ok, secret = pcall(issecretvalue, value)
  return ok and secret and true or false
end

local function CallPartyProgress(questID)
  local fn = C_TooltipInfo and C_TooltipInfo.GetQuestPartyProgress
  if type(fn) ~= "function" then return nil, "missing" end
  local ok, data = pcall(fn, questID, true, true)
  if not ok then ok, data = pcall(fn, questID, true) end
  if not ok then ok, data = pcall(fn, questID) end
  if not ok then return nil, "error" end
  return data, "ok"
end

local function UnitOnQuest(unit, questID)
  if type(unit) ~= "string" or unit == "" or unit == "player" then return nil end
  if C_QuestLog and type(C_QuestLog.IsUnitOnQuest) == "function" then
    local ok, on = pcall(C_QuestLog.IsUnitOnQuest, unit, questID)
    if ok and type(on) == "boolean" then return on end
  end
  if type(IsUnitOnQuest) == "function" and C_QuestLog and type(C_QuestLog.GetLogIndexForQuestID) == "function" then
    local ok, index = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
    if ok and type(index) == "number" then
      local ok2, on = pcall(IsUnitOnQuest, index, unit)
      if ok2 and type(on) == "boolean" then return on end
      if ok2 then return on and true or false end
    end
  end
  return nil
end

local function RosterMate(roster, text)
  if type(text) ~= "string" then return nil end
  text = text:gsub(":%s*$", "")
  if text == "" or text:find("%d") then return nil end
  for i = 1, #roster do
    local person = roster[i]
    if person.unit ~= "player" and (SamePerson(text, person.key) or SamePerson(text, person.short)) then
      return person
    end
  end
end

local function RevealLine(line)
  if Secret(line) then return nil, true end
  local text
  if type(line) == "string" then
    text = line
  elseif type(line) == "table" then
    text = line.leftText
    if text == nil then text = line.text end
  end
  if text == nil then return nil, false end
  if Secret(text) then return nil, true end
  if type(text) ~= "string" then return nil, false end
  text = Clean(text, 180)
  if text == "" then return nil, false end
  return text, false
end

local function LineRole(line)
  if type(line) ~= "table" then return nil end
  local kind = line.type
  if Secret(kind) then return nil end
  local names = Enum and Enum.TooltipDataLineType
  if not names or kind == nil then return nil end
  if names.QuestPlayer and kind == names.QuestPlayer then return "name" end
  if names.QuestTitle and kind == names.QuestTitle then return "skip" end
  if names.Blank and kind == names.Blank then return "skip" end
  if names.QuestObjective and kind == names.QuestObjective then return "objective" end
  return nil
end

local function ParseProgressText(text, line)
  local got, need = text:match("(%d+)%s*/%s*(%d+)")
  got, need = tonumber(got), tonumber(need)
  if got and need and need > 0 then
    return {
      fulfilled = ClampCount(got),
      required = ClampCount(need),
      done = got >= need,
      kind = "o",
      label = ObjectiveLabel(text),
    }
  end
  local pct = tonumber(text:match("(%d+)%s*%%"))
  if pct then
    pct = math.floor(pct)
    if pct < 0 then pct = 0 end
    if pct > 100 then pct = 100 end
    return {
      fulfilled = pct,
      required = 100,
      done = pct >= 100,
      kind = "p",
      label = ObjectiveLabel(text),
    }
  end
  if type(line) == "table" then
    local filled, required = line.numFulfilled, line.numRequired
    if not Secret(filled) and not Secret(required) then
      filled, required = tonumber(filled), tonumber(required)
      if filled and required and required > 0 then
        return {
          fulfilled = ClampCount(filled),
          required = ClampCount(required),
          done = filled >= required,
          kind = "o",
          label = ObjectiveLabel(text),
        }
      end
    end
  end
end

local function PartyLines(data)
  if type(data) ~= "table" or Secret(data) then return nil end
  local lines = data.lines
  if Secret(lines) then return nil end
  if type(lines) == "table" then return lines end
  if type(data[1]) == "string" or type(data[1]) == "table" then return data end
  return {}
end

local function GroupPartyLines(lines, roster)
  local blocks, current, tainted = {}, nil, false
  for i = 1, #lines do
    local line = lines[i]
    if Secret(line) then
      tainted = true
      if current then current.secret = true end
    else
      local role = LineRole(line)
      local text, secret = RevealLine(line)
      if secret then
        tainted = true
        if current then current.secret = true end
      elseif role ~= "skip" and text then
        local person = RosterMate(roster, text)
        local asName = role == "name" or (role ~= "objective" and person ~= nil)
        if asName then
          if person then
            local block = blocks[person.key]
            if not block then
              block = { objs = {}, secret = false }
              blocks[person.key] = block
            end
            current = block
          else
            current = nil
          end
        elseif current then
          local parsed = ParseProgressText(text, line)
          if parsed and #current.objs < UI.maxObjectives then
            current.objs[#current.objs + 1] = parsed
          end
        end
      end
    end
  end
  return blocks, tainted
end

local function UsefulLabel(text)
  local flat = Flat(ObjectiveLabel(text or ""))
  if flat == "" or flat == "objective" then return nil end
  return flat
end

local function StampTip(src, index)
  return {
    index = index,
    fulfilled = src.fulfilled,
    required = src.required,
    done = src.done and true or false,
    kind = src.kind == "p" and "p" or "o",
    label = src.label,
  }
end

local function AlignTipObjectives(parsed, playerQuest)
  local playerObjs = (playerQuest and playerQuest.objectives) or {}
  if #parsed == 0 or #playerObjs == 0 then return {} end
  local function byIndex()
    local list, n = {}, #parsed
    if #playerObjs < n then n = #playerObjs end
    for i = 1, n do list[#list + 1] = StampTip(parsed[i], playerObjs[i].index) end
    return list
  end
  local function byLabel()
    local list, used = {}, {}
    for p = 1, #playerObjs do
      local want = UsefulLabel(playerObjs[p].label)
      if want then
        for t = 1, #parsed do
          if not used[t] and UsefulLabel(parsed[t].label) == want then
            used[t] = true
            list[#list + 1] = StampTip(parsed[t], playerObjs[p].index)
            break
          end
        end
      end
    end
    return list
  end
  if #parsed ~= #playerObjs then return byLabel() end
  local scrambled, comparable = false, 0
  for i = 1, #parsed do
    local left, right = UsefulLabel(parsed[i].label), UsefulLabel(playerObjs[i].label)
    if left and right then
      comparable = comparable + 1
      if left ~= right then scrambled = true end
    end
  end
  if not scrambled then return byIndex() end
  local leftover, sameSet = {}, comparable == #parsed
  for i = 1, #playerObjs do
    local label = UsefulLabel(playerObjs[i].label)
    if label then leftover[label] = (leftover[label] or 0) + 1 end
  end
  for i = 1, #parsed do
    local label = UsefulLabel(parsed[i].label)
    if not label or not leftover[label] or leftover[label] < 1 then
      sameSet = false
      break
    end
    leftover[label] = leftover[label] - 1
  end
  if sameSet then return byLabel() end
  return byIndex()
end

local function NoteTipProgress(prev, aligned, questID)
  if not prev or prev.blank then return end
  for i = 1, #aligned do
    local obj = aligned[i]
    local old = ObjectiveAt(prev, obj.index)
    if old and (obj.fulfilled > old.fulfilled or (obj.done and not old.done)) then
      Bump(questID, obj.index)
    end
  end
end

local function TipHolder(person)
  local data = FindMember(person)
  if data and data.seen then return nil end
  if not data then
    data = { quests = {}, seen = false }
    members[person.key] = data
  end
  if not data.tip then data.tip = { asked = {}, on = {}, quests = {} } end
  return data
end

local function ApplyTip(person, questID, block, status, tainted, playerQuest)
  if status == "error" then return end
  local data = TipHolder(person)
  if not data then return end
  local tip = data.tip
  local prev = tip.quests[questID]
  if not block then
    if tainted and prev and not prev.blank then
      tip.asked[questID] = true
      tip.on[questID] = true
      tip.heard = true
      return
    end
    local on = UnitOnQuest(person.unit, questID)
    if on == nil then return end
    tip.asked[questID] = true
    tip.heard = true
    tip.on[questID] = on and true or false
    if on then
      tip.quests[questID] = { objectives = {}, blank = true }
    else
      tip.quests[questID] = nil
    end
    return
  end
  local aligned = AlignTipObjectives(block.objs, playerQuest)
  if block.secret and prev and not prev.blank then
    if #aligned == 0 then
      tip.asked[questID] = true
      tip.on[questID] = true
      tip.heard = true
      return
    end
    local seen = {}
    for i = 1, #aligned do seen[aligned[i].index] = true end
    for i = 1, #prev.objectives do
      local old = prev.objectives[i]
      if not seen[old.index] then aligned[#aligned + 1] = old end
    end
  end
  tip.asked[questID] = true
  tip.on[questID] = true
  tip.heard = true
  if #aligned == 0 then
    tip.quests[questID] = { objectives = {}, blank = true }
  else
    NoteTipProgress(prev, aligned, questID)
    tip.quests[questID] = { objectives = aligned, blank = false }
  end
end

local function PullPartyProgress(roster)
  local others = false
  for i = 1, #roster do
    if roster[i].unit ~= "player" then others = true break end
  end
  if not others then return end
  local mineKey = MyKey()
  local mine = mineKey and members[mineKey]
  if not mine or not mine.order then return end
  for i = 1, #mine.order do
    local questID = mine.order[i]
    local playerQuest = mine.quests[questID]
    local data, status = CallPartyProgress(questID)
    local blocks, tainted = {}, false
    if status == "ok" then
      if data == nil then
        blocks, tainted = {}, false
      else
        local lines = PartyLines(data)
        if not lines then
          status = "error"
        else
          blocks, tainted = GroupPartyLines(lines, roster)
        end
      end
    end
    if status ~= "error" then
      for r = 1, #roster do
        local person = roster[r]
        if person.unit ~= "player" then
          ApplyTip(person, questID, blocks[person.key], status, tainted, playerQuest)
        end
      end
    end
  end
end

-- The first time a quest is seen, its counts are only remembered. A later
-- increase (a kill, a picked-up item, or a finished objective) floats that
-- objective, and its quest, above the rest.
local function NoteProgress()
  local liveKeys = {}
  for key, data in pairs(members) do
    if type(key) == "string" and data and data.quests then
      liveKeys[key] = true
      local prev = seenObj[key]
      local known = prev ~= nil
      if not prev then
        prev = {}
        seenObj[key] = prev
      end
      local ready = seenReady[key]
      if not ready then
        ready = {}
        seenReady[key] = ready
      end
      local liveQuests = {}
      for questID, quest in pairs(data.quests) do
        liveQuests[questID] = true
        local bag = prev[questID]
        local seenQuest = bag ~= nil
        if not bag then
          bag = {}
          prev[questID] = bag
        end
        local function watch(index, fulfilled, done)
          local stamp = (fulfilled or 0) * 2 + (done and 1 or 0)
          local before = bag[index]
          bag[index] = stamp
          if known and seenQuest and type(before) == "number" and stamp > before then
            Bump(questID, index)
          end
        end
        local objectives = quest.objectives
        if objectives and #objectives > 0 then
          local liveIdx = {}
          for i = 1, #objectives do
            local obj = objectives[i]
            liveIdx[obj.index] = true
            watch(obj.index, obj.fulfilled, obj.done)
          end
          for index in pairs(bag) do
            if not liveIdx[index] then bag[index] = nil end
          end
        else
          watch(0, quest.complete and 1 or 0, quest.complete and true or false)
        end
        if known and seenQuest and quest.complete and ready[questID] == false then
          Bump(questID)
        end
        ready[questID] = quest.complete and true or false
      end
      for questID in pairs(prev) do
        if not liveQuests[questID] then
          prev[questID] = nil
          ready[questID] = nil
          objectiveHot[questID] = nil
          questHot[questID] = nil
        end
      end
    end
  end
  for key in pairs(seenObj) do
    if not liveKeys[key] then
      seenObj[key] = nil
      seenReady[key] = nil
    end
  end
end

local function PlayerOnQuest(questID)
  if not (C_QuestLog and C_QuestLog.IsOnQuest) then return false end
  local ok, on = pcall(C_QuestLog.IsOnQuest, questID)
  return ok and on and true or false
end

-- nil when this client cannot say. A watch type of 0 is still watched.
local function NativeWatched(questID)
  if C_QuestLog and C_QuestLog.GetQuestWatchType then
    local ok, watchType = pcall(C_QuestLog.GetQuestWatchType, questID)
    if ok then return watchType ~= nil end
  end
  local index
  if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
    local ok, value = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
    if ok and type(value) == "number" and value > 0 then index = value end
  end
  if index and type(IsQuestWatched) == "function" then
    local ok, watched = pcall(IsQuestWatched, index)
    if ok then return watched and true or false end
  end
end

local function IsUntracked(questID)
  if PlayerOnQuest(questID) then
    local watched = NativeWatched(questID)
    if watched ~= nil then return not watched end
  end
  local bag = db and db.untracked
  return bag and bag[tostring(questID)] and true or false
end

local function ToggleUntracked(questID)
  if PlayerOnQuest(questID) then
    local watched = NativeWatched(questID)
    if watched ~= nil then
      if watched then
        if C_QuestLog and C_QuestLog.RemoveQuestWatch then pcall(C_QuestLog.RemoveQuestWatch, questID) end
        if type(RemoveQuestWatch) == "function" and not (C_QuestLog and C_QuestLog.RemoveQuestWatch) then
          local index
          if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
            local ok, value = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
            if ok and type(value) == "number" then index = value end
          end
          if index then pcall(RemoveQuestWatch, index) end
        end
      else
        if C_QuestLog and C_QuestLog.AddQuestWatch then pcall(C_QuestLog.AddQuestWatch, questID) end
        if type(AddQuestWatch) == "function" and not (C_QuestLog and C_QuestLog.AddQuestWatch) then
          local index
          if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
            local ok, value = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
            if ok and type(value) == "number" then index = value end
          end
          if index then pcall(AddQuestWatch, index) end
        end
      end
      ScheduleRefresh()
      return
    end
  end
  if type(db.untracked) ~= "table" then db.untracked = {} end
  local key = tostring(questID)
  if db.untracked[key] then db.untracked[key] = nil else db.untracked[key] = true end
  ScheduleRefresh()
end

-- Party-only quests are not in the local log. Dropping their untracked flag
-- before those members report puts them back in the tracked list after a reload.
local function GroupMayStillReport(roster)
  local grouped = (IsInGroup and IsInGroup()) or (IsInRaid and IsInRaid())
  local others = 0
  for i = 1, #roster do
    if roster[i].unit ~= "player" then others = others + 1 end
  end
  if grouped and others == 0 then return true end
  for i = 1, #roster do
    local person = roster[i]
    if person.unit ~= "player" then
      local data = FindMember(person)
      if not data or not data.seen then return true end
    end
  end
  return false
end

local function PruneUntracked(roster)
  if type(db.untracked) ~= "table" then return end
  local live = {}
  for _, data in pairs(members) do
    if data and data.quests then
      for questID in pairs(data.quests) do live[tostring(questID)] = true end
    end
  end
  local waiting = GroupMayStillReport(roster)
  for key in pairs(db.untracked) do
    if not live[tostring(key)] and not waiting then db.untracked[key] = nil end
  end
end

local function QuestPresentation(questID, roster)
  local mineQuest
  for i = 1, #roster do
    if roster[i].unit == "player" then
      mineQuest = QuestBy(roster[i], questID)
      break
    end
  end
  local title = (mineQuest and mineQuest.title) or "Quest"
  local haveMine = mineQuest ~= nil
  local level = mineQuest and mineQuest.level
  if not haveMine then
    for i = 1, #roster do
      if roster[i].unit ~= "player" then
        local quest = QuestBy(roster[i], questID)
        if quest and quest.title and quest.title ~= "" then
          title = quest.title
          if not level and quest.level then level = quest.level end
          break
        end
      end
    end
  end
  if type(level) ~= "number" or level <= 0 then
    level = nil
    for i = 1, #roster do
      local quest = QuestBy(roster[i], questID)
      if quest and quest.level and quest.level > 0 then level = quest.level break end
    end
  end
  if type(level) ~= "number" or level <= 0 then level = nil end
  return title, level, mineQuest, haveMine
end

local function CollectQuests(roster)
  local list, seen = {}, {}
  local function add(questID)
    if seen[questID] or not ShouldShow(questID, roster) then return end
    seen[questID] = true
    list[#list + 1] = questID
  end
  local mine = members[MyKey()]
  if mine and mine.order then
    for i = 1, #mine.order do add(mine.order[i]) end
  end
  local extras = {}
  for i = 1, #roster do
    local person = roster[i]
    if person.unit ~= "player" then
      local data = FindMember(person)
      if data and data.seen then
        for questID, quest in pairs(data.quests) do
          if not seen[questID] then
            extras[#extras + 1] = { id = questID, title = quest.title or "" }
          end
        end
      end
    end
  end
  table.sort(extras, function(a, b)
    if a.title == b.title then return a.id < b.id end
    return a.title < b.title
  end)
  for i = 1, #extras do add(extras[i].id) end
  return list
end

local function OrderQuests(list, useHot)
  local stable = {}
  for i = 1, #list do stable[list[i]] = i end
  table.sort(list, function(a, b)
    if useHot then
      local ha, hb = questHot[a] or 0, questHot[b] or 0
      if ha ~= hb then return ha > hb end
    end
    local ra = sortRank and sortRank[a]
    local rb = sortRank and sortRank[b]
    if ra ~= rb then
      if not ra then return false end
      if not rb then return true end
      return ra < rb
    end
    return stable[a] < stable[b]
  end)
  return list
end

local function SplitQuests(roster)
  local tracked, parked = {}, {}
  local all = CollectQuests(roster)
  for i = 1, #all do
    if IsUntracked(all[i]) then parked[#parked + 1] = all[i]
    else tracked[#tracked + 1] = all[i] end
  end
  OrderQuests(tracked, true)
  OrderQuests(parked, false)
  while #tracked > UI.maxQuests do table.remove(tracked) end
  return tracked, parked
end

local function ApplySort(mode)
  local roster = Roster()
  local all = CollectQuests(roster)
  local items = {}
  for i = 1, #all do
    local title, level = QuestPresentation(all[i], roster)
    items[#items + 1] = {
      id = all[i],
      title = (title or ""):lower(),
      level = level or 0,
      hasLevel = level ~= nil,
    }
  end
  table.sort(items, function(a, b)
    if mode == "level" then
      if a.hasLevel ~= b.hasLevel then return a.hasLevel end
      if a.level ~= b.level then return a.level < b.level end
    end
    if a.title ~= b.title then return a.title < b.title end
    return a.id < b.id
  end)
  sortRank = {}
  for i = 1, #items do sortRank[items[i].id] = i end
  sortMode = mode
  questHot = {}
  objectiveHot = {}
  if SyncSortButtons then SyncSortButtons() end
  ScheduleRefresh()
end

local function ObjectiveRows(questID, roster)
  local byIndex = {}
  for i = 1, #roster do
    local quest = QuestBy(roster[i], questID)
    if quest then
      if #quest.objectives == 0 then
        local bare = byIndex[0]
        if not bare then
          byIndex[0] = { index = 0, label = quest.complete and "Turn in" or "Accepted", kind = "o" }
        elseif quest.complete then
          bare.label = "Turn in"
        end
      end
      for o = 1, #quest.objectives do
        local obj = quest.objectives[o]
        local have = byIndex[obj.index]
        if not have then
          byIndex[obj.index] = { index = obj.index, label = obj.label, kind = obj.kind }
        elseif roster[i].unit == "player" and obj.label and obj.label ~= "" then
          have.label = obj.label
          have.kind = obj.kind
        end
      end
    end
  end
  local list = {}
  for _, obj in pairs(byIndex) do list[#list + 1] = obj end
  local hot = objectiveHot[questID]
  table.sort(list, function(a, b)
    local ha = hot and hot[a.index] or 0
    local hb = hot and hot[b.index] or 0
    if ha ~= hb then return ha > hb end
    return a.index < b.index
  end)
  if not db.hideFinished then return list end
  local kept = {}
  for i = 1, #list do
    local info = list[i]
    local allDone = #roster > 0
    for p = 1, #roster do
      local person = roster[p]
      local quest, data = QuestBy(person, questID)
      local done = false
      if data and data.seen and quest then
        if info.index == 0 then
          done = quest.complete and true or false
        else
          local obj = ObjectiveAt(quest, info.index)
          done = obj and obj.done and true or false
        end
      elseif person.unit ~= "player" and data and data.tip and data.tip.asked and data.tip.asked[questID] and data.tip.on and data.tip.on[questID] then
        local tquest = data.tip.quests[questID]
        if tquest and not tquest.blank and info.index ~= 0 then
          local obj = ObjectiveAt(tquest, info.index)
          done = obj and obj.done and true or false
        end
      end
      if not done then allDone = false break end
    end
    if not allDone then kept[#kept + 1] = info end
  end
  if #kept == 0 and #list > 0 then
    kept[1] = { index = -1, label = "Done", kind = "o", summary = true }
  end
  return kept
end

local function FormatCount(obj)
  local text
  if obj.kind == "p" then
    local pct = 0
    if obj.required > 0 then pct = math.floor(obj.fulfilled / obj.required * 100 + 0.5) end
    if obj.done then pct = 100 end
    text = pct .. "%"
  elseif obj.required > 0 then
    text = obj.fulfilled .. "/" .. obj.required
  else
    text = obj.done and "Done" or "No"
  end
  if obj.done then return text, C.good end
  if obj.fulfilled > 0 then return text, C.text end
  return text, C.dim
end

local TIP_COUNT = "On the quest. This count is from the game tooltip, so the detail is limited to what that tooltip sent."
local TIP_NONE = "On the quest. The game tooltip did not include a count."

local function Cell(person, questID, rowInfo)
  local quest, data = QuestBy(person, questID)
  if data and data.seen then
    if not quest then return "—", C.dim end
    if rowInfo.summary then return "Done", C.good end
    if rowInfo.index == 0 then
      if quest.complete then return "Yes", C.good end
      return "No", C.dim
    end
    local obj = ObjectiveAt(quest, rowInfo.index)
    if not obj then return "—", C.dim end
    return FormatCount(obj)
  end
  local tip = data and data.tip
  if person.unit == "player" or not tip or not tip.asked or not tip.asked[questID] then
    return "...", C.dim
  end
  if not tip.on or not tip.on[questID] then return "—", C.dim end
  local tquest = tip.quests and tip.quests[questID]
  if not tquest or tquest.blank or rowInfo.index == 0 then
    return "", C.dim, TIP_NONE
  end
  if rowInfo.summary then
    local done = #tquest.objectives > 0
    for i = 1, #tquest.objectives do
      if not tquest.objectives[i].done then done = false break end
    end
    if done then return "Done", C.good, TIP_COUNT end
    return "", C.dim, TIP_NONE
  end
  local obj = ObjectiveAt(tquest, rowInfo.index)
  if not obj then return "", C.dim, TIP_NONE end
  local text, color = FormatCount(obj)
  return text, color, TIP_COUNT
end

local function ClassColor(person)
  if person and not person.online then return C.dim end
  local colors = RAID_CLASS_COLORS
  local c = colors and person and person.class and colors[person.class]
  if c then return { c.r, c.g, c.b, 1 } end
  return C.gold
end

local function Metrics(cols)
  local width = 0
  if scroll then width = scroll:GetWidth() or 0 end
  if width < 40 then
    width = ((frame and frame:GetWidth()) or DEFAULTS.width) - 32
  end
  cols = math.max(1, cols or 1)
  local minLabel, minCol = 110, UI.colW
  local spare = width - minLabel - cols * minCol
  local labelW, colW
  if spare >= 0 then
    local labelSpare = spare * 0.35
    labelW = minLabel + labelSpare
    colW = minCol + (spare - labelSpare) / cols
  else
    labelW = math.max(80, width - cols * minCol)
    colW = math.max(40, (width - labelW) / cols)
  end
  return labelW, colW, width
end

local function PlaceColumns(row, count, spanWidth, labelW, colW)
  labelW = labelW or UI.labelW
  colW = colW or UI.colW
  if row.span then
    row.label:SetWidth(spanWidth or (labelW + colW))
  else
    row.label:SetWidth(math.max(40, labelW - 10))
  end
  for i = 1, UI.maxCols do
    local cell = row.cells[i]
    if i <= count and not row.span then
      cell:Show()
      cell:ClearAllPoints()
      cell:SetPoint("LEFT", row, "LEFT", labelW + (i - 1) * colW, 0)
      cell:SetWidth(math.max(20, colW - 2))
    else
      cell:Hide()
    end
  end
end

local function SpokenStories()
  return Spoken and Spoken.HasStory and Spoken.PlayStory and Spoken.StopStory and Spoken.DressBoxButton
end

-- The play button is drawn on each person's own screen. Spoken hides a quest that
-- this character cannot voice, so another player can be missing the icon for a
-- reason that only shows up in their install.
local function VoiceReport()
  local lines = {}
  local function line(ok, text)
    local mark = ok and "|cff6fd37aOK|r" or "|cffc44d38No|r"
    lines[#lines + 1] = mark .. "  " .. text
  end
  if not Spoken then
    line(false, "Spoken is not installed.")
    lines[#lines + 1] = "The play button needs Spoken, Spoken Quests, and a voice pack on this character."
    return table.concat(lines, "\n")
  end
  line(true, "Spoken is installed.")
  local api = SpokenStories() and true or false
  line(api, api and "This Spoken can draw the play button." or "Update Spoken. This one cannot draw the play button.")
  if Spoken.PartStatus then
    local ok, state, words = pcall(Spoken.PartStatus, Spoken, "quests")
    if ok and type(words) == "string" and words ~= "" then
      line(state == "ok", words)
    else
      line(false, "Spoken Quests did not report its status.")
    end
  else
    local supports = Spoken.Supports and Spoken:Supports("story:quest")
    line(supports and true or false, supports and "Spoken Quests is installed." or "Spoken Quests is not installed.")
    if Spoken.IsPartOn then
      local onOk, on = pcall(Spoken.IsPartOn, Spoken, "quests")
      on = onOk and on and true or false
      line(on, on and "Quest voices are switched on." or "Quest voices are switched off in Spoken.")
    end
  end
  local voiced, total = 0, 0
  if api and ReadMine then ReadMine() end
  local mine = api and members[MyKey()]
  if mine and mine.quests then
    for id in pairs(mine.quests) do
      total = total + 1
      local hasOk, has = pcall(Spoken.HasStory, Spoken, "quest", id)
      if hasOk and has then voiced = voiced + 1 end
    end
  end
  line(voiced > 0, voiced .. " of " .. total .. " quests in your log have a voice line.")
  lines[#lines + 1] = "Each person sees the button only for quests their own Spoken can voice."
  return table.concat(lines, "\n")
end

local function PlayGlyph(button)
  if not button or not button.SetState or not Spoken or not Spoken.IsPlayingStory then return end
  local playing = button.questID and Spoken:IsPlayingStory("quest", button.questID)
  button:SetState(playing and "stop" or "play")
end

local function RefreshPlayGlyphs()
  for i = 1, #rows do
    local play = rows[i].play
    if play and play:IsShown() then PlayGlyph(play) end
  end
end

local spokenWatch
local function WatchSpoken()
  if spokenWatch or not (Spoken and Spoken.RegisterCallback) then return end
  spokenWatch = true
  Spoken:RegisterCallback("AUDIO_CHANGED", RefreshPlayGlyphs)
  Spoken:RegisterCallback("PART_SWITCHED", function() ScheduleRefresh() end)
  Spoken:RegisterCallback("VOICE_PACKS_LOADED", function() ScheduleRefresh() end)
end

local function EnsurePlay(row)
  if row.play then return row.play end
  local button = CreateFrame("Button", nil, row)
  button:SetSize(14, 14)
  button:SetFrameLevel((row:GetFrameLevel() or 0) + 5)
  row.play = button
  return button
end

local function OpenQuest(questID)
  if type(questID) ~= "number" then return end
  if C_QuestLog and C_QuestLog.IsOnQuest then
    local ok, on = pcall(C_QuestLog.IsOnQuest, questID)
    if not ok or not on then return end
  end
  if InCombatLockdown and InCombatLockdown() then return end
  if QuestMapFrame_OpenToQuestDetails then
    pcall(QuestMapFrame_OpenToQuestDetails, questID)
    return
  end
  local index
  if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
    local ok, value = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
    if ok and type(value) == "number" then index = value end
  end
  if index and QuestLog_OpenToQuest then
    pcall(QuestLog_OpenToQuest, index, true)
    return
  end
  if index and QuestLogFrame and ShowUIPanel then
    if SelectQuestLogEntry then pcall(SelectQuestLogEntry, index) end
    pcall(ShowUIPanel, QuestLogFrame)
    if QuestLog_SetSelection then pcall(QuestLog_SetSelection, index) end
  end
end

local function DressPlay(button)
  if button.dressed or not SpokenStories() then return button.dressed end
  local ok = pcall(Spoken.DressBoxButton, Spoken, button)
  if ok and button.SetBox then pcall(button.SetBox, button, "QuestLog-icon-ticksquare", 14, 14) end
  button.dressed = ok and true or false
  if not ok then return false end
  button:SetScript("OnClick", function(self)
    local id = self.questID
    if not id or not SpokenStories() then return end
    if not Spoken:StopStory("quest", id) then Spoken:PlayStory("quest", id) end
    PlayGlyph(self)
  end)
  button:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    local playing = Spoken.IsPlayingStory and self.questID and Spoken:IsPlayingStory("quest", self.questID)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(playing and "Stop" or "Play", C.gold[1], C.gold[2], C.gold[3])
    GameTooltip:AddLine("Play this quest's voice line.", C.text[1], C.text[2], C.text[3], true)
    GameTooltip:Show()
  end)
  button:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  return true
end

-- The usable quest item Blizzard draws on the objective tracker. The log index
-- API is GetQuestLogSpecialItemInfo; UseQuestLogSpecialItem is protected, so
-- the button is secure and the rest of the row stays a normal frame.
local function ItemLocked()
  return InCombatLockdown and InCombatLockdown()
end

local function ItemIDFromLink(link)
  if type(link) ~= "string" then return nil end
  local id = link:match("item:(%d+)")
  return id and tonumber(id) or nil
end

local function QuestLogIndex(questID)
  if type(questID) ~= "number" then return nil end
  if not (C_QuestLog and C_QuestLog.GetLogIndexForQuestID) then return nil end
  local ok, value = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
  if ok and type(value) == "number" and value > 0 then return value end
  return nil
end

local function ShowQuestMenu(owner, questID)
  if type(questID) ~= "number" or not frame then return end
  if GameTooltip then GameTooltip:Hide() end

  local function questTitle()
    if C_QuestLog and C_QuestLog.GetTitleForQuestID then
      local ok, text = pcall(C_QuestLog.GetTitleForQuestID, questID)
      if ok and type(text) == "string" and text ~= "" then return text end
    end
    return "Quest"
  end

  local function selectQuest()
    local index = QuestLogIndex(questID)
    if C_QuestLog and C_QuestLog.SetSelectedQuest then pcall(C_QuestLog.SetSelectedQuest, questID) end
    if index and SelectQuestLogEntry then pcall(SelectQuestLogEntry, index) end
    return index
  end

  local function canShare()
    if not (IsInGroup and IsInGroup()) then return false end
    if C_QuestLog and C_QuestLog.IsPushableQuest then
      local ok, value = pcall(C_QuestLog.IsPushableQuest, questID)
      if ok then return value and true or false end
    end
    return true
  end

  local function canAbandon()
    if C_QuestLog and C_QuestLog.CanAbandonQuest then
      local ok, value = pcall(C_QuestLog.CanAbandonQuest, questID)
      if ok then return value and true or false end
    end
    return true
  end

  local focused = false
  if C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID then
    local ok, id = pcall(C_SuperTrack.GetSuperTrackedQuestID)
    focused = ok and id == questID
  end

  local function viewQuest()
    OpenQuest(questID)
  end

  local function linkQuest()
    local link
    if type(GetQuestLink) == "function" then
      local ok, value = pcall(GetQuestLink, questID)
      if ok and type(value) == "string" and value ~= "" then link = value end
    end
    if not link then
      local level = 0
      if C_QuestLog and C_QuestLog.GetQuestDifficultyLevel then
        local ok, value = pcall(C_QuestLog.GetQuestDifficultyLevel, questID)
        if ok and type(value) == "number" then level = value end
      end
      link = string.format("|cffffff00|Hquest:%d:%d|h[%s]|h|r", questID, level, questTitle())
    end
    if ChatEdit_InsertLink and ChatEdit_InsertLink(link) then return end
    if ChatFrame_OpenChat then ChatFrame_OpenChat(link) end
  end

  local function focusQuest()
    if not (C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID) then return end
    pcall(C_SuperTrack.SetSuperTrackedQuestID, focused and 0 or questID)
  end

  local function trackQuest()
    ToggleUntracked(questID)
  end

  local function shareQuest()
    if not canShare() then return end
    local index = selectQuest()
    if index and type(QuestLogPushQuest) == "function" then pcall(QuestLogPushQuest, index) end
  end

  local function abandonQuest()
    if not canAbandon() or not StaticPopup_Show then return end
    selectQuest()
    if C_QuestLog and C_QuestLog.SetAbandonQuest then pcall(C_QuestLog.SetAbandonQuest)
    elseif SetAbandonQuest then pcall(SetAbandonQuest)
    else return end
    local items
    if C_QuestLog and C_QuestLog.GetAbandonQuestItems then
      local ok, value = pcall(C_QuestLog.GetAbandonQuestItems)
      if ok then items = value end
    elseif GetAbandonQuestItems then
      local ok, value = pcall(GetAbandonQuestItems)
      if ok then items = value end
    end
    local name = GetAbandonQuestName and GetAbandonQuestName() or questTitle()
    if type(items) == "string" and items ~= "" then
      if StaticPopup_Hide then StaticPopup_Hide("ABANDON_QUEST") end
      StaticPopup_Show("ABANDON_QUEST_WITH_ITEMS", name, items)
    else
      if StaticPopup_Hide then StaticPopup_Hide("ABANDON_QUEST_WITH_ITEMS") end
      StaticPopup_Show("ABANDON_QUEST", name)
    end
  end

  local trackLabel = IsUntracked(questID) and "Track" or (OBJECTIVES_STOP_TRACKING or "Stop Tracking")
  local focusLabel = focused and "Remove Focus" or "Focus"
  local entries
  if not PlayerOnQuest(questID) then
    local holder
    local roster = Roster()
    for i = 1, #roster do
      local person = roster[i]
      if person.unit ~= "player" then
        local quest, data = QuestBy(person, questID)
        if quest and data and data.seen then holder = person break end
      end
    end
    local shownTitle = questTitle()
    if shownTitle == "Quest" then
      local title = QuestPresentation(questID, roster)
      if type(title) == "string" and title ~= "" then shownTitle = title end
    end
    entries = {
      { text = shownTitle, title = true },
      {
        text = "Request Quest",
        disabled = not holder,
        func = function()
          if holder and GroupChannel() then
            SendRaw("S" .. US .. tostring(questID) .. US .. holder.key)
          end
        end,
      },
      { text = CANCEL or "Cancel" },
    }
  else
    entries = {
      { text = questTitle(), title = true },
      { text = OBJECTIVES_VIEW_IN_QUESTLOG or "View in Quest Log", func = viewQuest },
      { text = "Link Quest", func = linkQuest },
    }
    if C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
      entries[#entries + 1] = { text = focusLabel, func = focusQuest }
    end
    entries[#entries + 1] = { text = trackLabel, func = trackQuest }
    entries[#entries + 1] = { text = SHARE_QUEST or "Share Quest", func = shareQuest, disabled = not canShare() }
    entries[#entries + 1] = { text = ABANDON_QUEST or "Abandon Quest", func = abandonQuest, disabled = not canAbandon() }
    entries[#entries + 1] = { text = CANCEL or "Cancel" }
  end

  if MenuUtil and MenuUtil.CreateContextMenu then
    MenuUtil.CreateContextMenu(owner or frame, function(_, root)
      for i = 1, #entries do
        local entry = entries[i]
        if entry.title and root.CreateTitle then
          root:CreateTitle(entry.text)
        else
          local button = root:CreateButton(entry.text, entry.func or function() end)
          if entry.disabled and button and button.SetEnabled then pcall(button.SetEnabled, button, false) end
        end
      end
    end)
    return
  end
  if not (UIDropDownMenu_Initialize and ToggleDropDownMenu and UIDropDownMenu_CreateInfo and UIDropDownMenu_AddButton) then return end
  if not frame.questMenu then
    frame.questMenu = CreateFrame("Frame", "PartyQuestsQuestMenu", frame, "UIDropDownMenuTemplate")
  end
  UIDropDownMenu_Initialize(frame.questMenu, function()
    for i = 1, #entries do
      local entry = entries[i]
      if not entry.title then
        local info = UIDropDownMenu_CreateInfo()
        info.text = entry.text
        info.func = entry.func
        info.disabled = entry.disabled
        info.notCheckable = true
        UIDropDownMenu_AddButton(info)
      end
    end
  end, "MENU")
  ToggleDropDownMenu(1, nil, frame.questMenu, "cursor", 0, 0)
  if DropDownList1 then
    DropDownList1:SetFrameStrata("TOOLTIP")
  end
end

local function SpecialItem(questID, complete)
  if type(GetQuestLogSpecialItemInfo) ~= "function" then return nil end
  local index = QuestLogIndex(questID)
  if not index then return nil end
  local ok, link, texture, charges, showWhenComplete = pcall(GetQuestLogSpecialItemInfo, index)
  if not ok or type(link) ~= "string" or link == "" then return nil end
  if complete and showWhenComplete == false then return nil end
  local itemID = ItemIDFromLink(link)
  local name = link:match("%[(.-)%]")
  if not name or name == "" then name = link end
  local texOK = (type(texture) == "string" and texture ~= "") or (type(texture) == "number" and texture > 0)
  if not texOK then
    texture = nil
    if itemID and C_Item and C_Item.GetItemIconByID then
      local tok, tex = pcall(C_Item.GetItemIconByID, itemID)
      if tok and ((type(tex) == "string" and tex ~= "") or (type(tex) == "number" and tex > 0)) then
        texture = tex
      end
    end
    if not texture and itemID and type(GetItemIcon) == "function" then
      local tok, tex = pcall(GetItemIcon, itemID)
      if tok and ((type(tex) == "string" and tex ~= "") or (type(tex) == "number" and tex > 0)) then
        texture = tex
      end
    end
  end
  if not texture then return nil end
  return {
    index = index,
    link = link,
    texture = texture,
    itemID = itemID,
    name = name,
    charges = type(charges) == "number" and charges or nil,
  }
end

local function ItemAttribute(info)
  if info.itemID then return "item:" .. info.itemID end
  if type(info.link) == "string" and info.link:find("item:", 1, true) then return info.link end
  return info.name
end

local function ShowItemTooltip(self)
  if not GameTooltip then return end
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  local shown = false
  if self.logIndex and GameTooltip.SetQuestLogSpecialItem then
    shown = pcall(GameTooltip.SetQuestLogSpecialItem, GameTooltip, self.logIndex)
  end
  if not shown and self.itemID and GameTooltip.SetItemByID then
    shown = pcall(GameTooltip.SetItemByID, GameTooltip, self.itemID)
  end
  if not shown and type(self.itemLink) == "string" and self.itemLink:find("|H", 1, true) and GameTooltip.SetHyperlink then
    shown = pcall(GameTooltip.SetHyperlink, GameTooltip, self.itemLink)
  end
  if not shown then
    GameTooltip:SetText(self.itemName or "Quest Item", C.gold[1], C.gold[2], C.gold[3])
    GameTooltip:Show()
  end
end

local function ApplyItemCooldown(button, index)
  local cd = button.cooldown
  local icon = button.icon
  if icon then icon:SetVertexColor(1, 1, 1) end
  if not cd or type(GetQuestLogSpecialItemCooldown) ~= "function" or type(index) ~= "number" then return end
  local ok, start, duration, enable = pcall(GetQuestLogSpecialItemCooldown, index)
  if not ok or type(start) ~= "number" or type(duration) ~= "number" then
    if cd.Clear then pcall(cd.Clear, cd) end
    return
  end
  if duration > 0 and start > 0 then
    pcall(cd.SetCooldown, cd, start, duration)
  elseif cd.Clear then
    pcall(cd.Clear, cd)
  end
  if icon and duration > 0 and enable == 0 then
    icon:SetVertexColor(0.4, 0.4, 0.4)
  end
end

local function ParkQuestItem(button)
  button:SetAlpha(0)
  if button.SetHitRectInsets then
    pcall(button.SetHitRectInsets, button, 10000, 10000, 10000, 10000)
  end
end

local function ClaimQuestItem(button)
  button:SetAlpha(1)
  if button.SetHitRectInsets then
    pcall(button.SetHitRectInsets, button, 0, 0, 0, 0)
  end
end

local function PaintItemCount(button, charges)
  if not button.count then return end
  if type(charges) == "number" and charges > 1 then
    button.count:SetText(tostring(charges))
  else
    button.count:SetText("")
  end
end

local function EnsureItem(row)
  if row.item then return row.item end
  if ItemLocked() then return nil end
  local button
  local createdOK, created = pcall(CreateFrame, "Button", nil, row, "SecureActionButtonTemplate")
  if createdOK and created then
    button = created
    button.secure = true
  else
    button = CreateFrame("Button", nil, row)
    button.secure = false
  end
  button:SetSize(UI.itemSize, UI.itemSize)
  button:SetFrameLevel((row:GetFrameLevel() or 0) + 6)
  if button.RegisterForClicks then
    pcall(button.RegisterForClicks, button, "LeftButtonUp", "LeftButtonDown")
  end
  if button.secure then
    pcall(button.SetAttribute, button, "type", "item")
  else
    button:SetScript("OnClick", function(self)
      if ItemLocked() then return end
      if type(self.logIndex) ~= "number" or type(UseQuestLogSpecialItem) ~= "function" then return end
      pcall(UseQuestLogSpecialItem, self.logIndex)
    end)
  end
  local icon = button:CreateTexture(nil, "ARTWORK")
  icon:SetAllPoints()
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  button.icon = icon
  local cdOK, cd = pcall(CreateFrame, "Cooldown", nil, button, "CooldownFrameTemplate")
  if not cdOK or not cd then
    cdOK, cd = pcall(CreateFrame, "Cooldown", nil, button)
  end
  if cdOK and cd then
    cd:SetAllPoints(button)
    cd:EnableMouse(false)
    if cd.SetHideCountdownNumbers then pcall(cd.SetHideCountdownNumbers, cd, true) end
    button.cooldown = cd
  end
  local overlay = CreateFrame("Frame", nil, button)
  overlay:SetAllPoints()
  overlay:EnableMouse(false)
  if button.cooldown then overlay:SetFrameLevel(button.cooldown:GetFrameLevel() + 1) end
  local count = overlay:CreateFontString(nil, "OVERLAY")
  count:SetPoint("BOTTOMRIGHT", 1, 0)
  count:SetJustifyH("RIGHT")
  Font(count, 9, C.text, false)
  button.count = count
  button:SetScript("OnEnter", ShowItemTooltip)
  button:SetScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
  end)
  button:Hide()
  row.item = button
  return button
end

local function SameItem(button, info)
  if button.itemID and info.itemID then return button.itemID == info.itemID end
  return button.itemLink == info.link
end

local function ShowQuestItem(row, questID, info)
  if not info then return false end
  local button = row.item
  if ItemLocked() then
    if button and button:IsShown() and button.questID == questID and SameItem(button, info) then
      button.held = nil
      button.logIndex = info.index
      if info.texture then pcall(button.icon.SetTexture, button.icon, info.texture) end
      PaintItemCount(button, info.charges)
      ClaimQuestItem(button)
      ApplyItemCooldown(button, info.index)
      return true
    end
    secureDirty = true
    return false
  end
  button = EnsureItem(row)
  if not button then
    secureDirty = true
    return false
  end
  button.held = nil
  button.questID = questID
  button.logIndex = info.index
  button.itemID = info.itemID
  button.itemLink = info.link
  button.itemName = info.name
  if button.secure then
    local attr = ItemAttribute(info)
    if attr and button.GetAttribute and button:GetAttribute("item") ~= attr then
      pcall(button.SetAttribute, button, "item", attr)
    end
  end
  pcall(button.icon.SetTexture, button.icon, info.texture)
  button.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  PaintItemCount(button, info.charges)
  button:ClearAllPoints()
  button:SetPoint("LEFT", row, "LEFT", UI.nameX, 0)
  button:SetSize(UI.itemSize, UI.itemSize)
  ClaimQuestItem(button)
  button:Show()
  ApplyItemCooldown(button, info.index)
  return true
end

local function SweepQuestItems()
  for i = 1, #rows do
    local button = rows[i].item
    if button and button.held then
      if ItemLocked() then
        ParkQuestItem(button)
        secureDirty = true
      else
        button.held = nil
        button.questID = nil
        button.logIndex = nil
        button.itemID = nil
        button.itemLink = nil
        button.itemName = nil
        PaintItemCount(button, nil)
        if button.cooldown and button.cooldown.Clear then pcall(button.cooldown.Clear, button.cooldown) end
        button:Hide()
      end
    end
  end
end

local function AcquireRow()
  local row = CreateFrame("Frame", nil, content)
  row:SetHeight(18)
  row.bg = Solid(row, "BACKGROUND", C.row)
  row.bg:SetAllPoints()
  row.level = row:CreateFontString(nil, "OVERLAY")
  row.level:SetPoint("LEFT", UI.levelX, 0)
  row.level:SetWidth(UI.levelW)
  row.level:SetJustifyH("RIGHT")
  row.level:SetJustifyV("MIDDLE")
  row.level:SetWordWrap(false)
  Font(row.level, 12, C.text, false)
  row.level:Hide()
  row.label = row:CreateFontString(nil, "OVERLAY")
  row.label:SetPoint("LEFT", 6, 0)
  row.label:SetJustifyH("LEFT")
  row.label:SetJustifyV("MIDDLE")
  row.label:SetWordWrap(false)
  Font(row.label, 12, C.text, false)
  row.cells = {}
  for i = 1, UI.maxCols do
    local cell = row:CreateFontString(nil, "OVERLAY")
    cell:SetJustifyH("CENTER")
    cell:SetJustifyV("MIDDLE")
    cell:SetWordWrap(false)
    Font(cell, 12, C.text, false)
    row.cells[i] = cell
  end
  row:EnableMouse(true)
  row:SetScript("OnEnter", function(self)
    if self.base then Tint(self.bg, C.rowHi) end
    if not self.tipTitle or not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(self.tipTitle, C.gold[1], C.gold[2], C.gold[3])
    if self.tipBody and self.tipBody ~= "" then
      for line in self.tipBody:gmatch("[^\n]+") do
        GameTooltip:AddLine(line, C.text[1], C.text[2], C.text[3], true)
      end
    end
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function(self)
    if self.base then Tint(self.bg, self.base) end
    if GameTooltip then GameTooltip:Hide() end
  end)
  row:SetScript("OnMouseUp", function(self, button)
    if self.item and self.item:IsShown() and self.item:IsMouseOver() then return end
    if self.play and self.play:IsShown() and self.play:IsMouseOver() then return end
    if button == "RightButton" and self.questID then
      ShowQuestMenu(self, self.questID)
      return
    end
    if button ~= "LeftButton" or not db then return end
    if self.action == "toggle-untracked" then
      db.untrackedOpen = not db.untrackedOpen
      ScheduleRefresh()
      return
    end
    if self.action == "toggle-zone" and self.zoneName then
      if type(db.zonesCollapsed) ~= "table" then db.zonesCollapsed = {} end
      if db.zonesCollapsed[self.zoneName] then db.zonesCollapsed[self.zoneName] = nil
      else db.zonesCollapsed[self.zoneName] = true end
      ScheduleRefresh()
      return
    end
    if self.action == "quest" and self.questID then
      if IsShiftKeyDown and IsShiftKeyDown() then
        ToggleUntracked(self.questID)
      else
        OpenQuest(self.questID)
      end
    end
  end)
  row:SetScript("OnMouseWheel", function(_, delta)
    if scroll then
      local range = scroll:GetVerticalScrollRange() or 0
      local y = scroll:GetVerticalScroll() - delta * 36
      if y < 0 then y = 0 end
      if y > range then y = range end
      scroll:SetVerticalScroll(y)
    end
  end)
  return row
end

local function StatusText(roster)
  if #roster < 2 then return "Party members show up here as columns." end
  local waiting = {}
  for i = 1, #roster do
    local person = roster[i]
    if person.unit ~= "player" then
      local data = FindMember(person)
      local heard = data and data.tip and data.tip.heard
      if (not data or not data.seen) and not heard then waiting[#waiting + 1] = person.short end
    end
  end
  if #waiting > 0 then return "Waiting on " .. table.concat(waiting, ", ") end
  return ""
end

local function ApplyPosition()
  frame:ClearAllPoints()
  frame:SetPoint(db.point, UIParent, db.relPoint, db.x, db.y)
end

local function SavePosition()
  local point, _, relPoint, x, y = frame:GetPoint(1)
  if point and relPoint and type(x) == "number" and type(y) == "number" then
    db.point, db.relPoint, db.x, db.y = point, relPoint, x, y
  end
end

local function ApplySize()
  if not frame or not db then return end
  frame:SetSize(db.width, db.height)
end

local function SaveSize()
  if not db or not frame then return end
  db.width = frame:GetWidth()
  db.height = frame:GetHeight()
end

local function ResetPlacement()
  db.point, db.relPoint, db.x, db.y = DEFAULTS.point, DEFAULTS.relPoint, DEFAULTS.x, DEFAULTS.y
  db.width, db.height = DEFAULTS.width, DEFAULTS.height
  ApplyPosition()
  ApplySize()
end

local function SyncGrip()
  if not grip then return end
  if db and db.locked then grip:Hide() else grip:Show() end
end

local function SyncOptions()
  if not options then return end
  options.showCheck:SetChecked(db.shown and true or false)
  options.sharedCheck:SetChecked(db.onlyShared and true or false)
  options.finishedCheck:SetChecked(db.hideFinished and true or false)
  options.lockCheck:SetChecked(db.locked and true or false)
  options.blizzardCheck:SetChecked(db.hideBlizzard and true or false)
  options.zoneCheck:SetChecked(db.groupByZone and true or false)
  if options.opacity then
    options.opacity.setting = true
    options.opacity:SetValue(db.opacity)
    options.opacity.setting = nil
    if options.opacity.valueText then options.opacity.valueText:SetText(db.opacity .. "%") end
  end
  if options.voice then options.voice:SetText(VoiceReport()) end
end

local function Check(parent, text, tip, y, onClick)
  local box = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
  box:SetSize(24, 24)
  box:SetPoint("TOPLEFT", 16, y)
  if box.Text then box.Text:SetText("") end
  local label = box:CreateFontString(nil, "OVERLAY")
  label:SetPoint("LEFT", box, "RIGHT", 4, 0)
  label:SetJustifyH("LEFT")
  Font(label, 13, C.text, false)
  label:SetText(text)
  box:SetScript("OnClick", function(self)
    onClick(self:GetChecked() and true or false)
  end)
  box:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(text, C.gold[1], C.gold[2], C.gold[3])
    GameTooltip:AddLine(tip, C.text[1], C.text[2], C.text[3], true)
    GameTooltip:Show()
  end)
  box:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  return box
end

local function TextButton(parent, text, width)
  local button = CreateFrame("Button", nil, parent, "BackdropTemplate")
  button:SetSize(width, 22)
  Paint(button, C.row, C.border)
  local label = button:CreateFontString(nil, "OVERLAY")
  label:SetPoint("CENTER")
  Font(label, 12, C.text, false)
  label:SetText(text)
  button:SetScript("OnEnter", function(self)
    self:SetBackdropColor(C.rowHi[1], C.rowHi[2], C.rowHi[3], 1)
    self:SetBackdropBorderColor(C.gold[1], C.gold[2], C.gold[3], 1)
    label:SetTextColor(C.gold[1], C.gold[2], C.gold[3], 1)
  end)
  button:SetScript("OnLeave", function(self)
    self:SetBackdropColor(C.row[1], C.row[2], C.row[3], 1)
    self:SetBackdropBorderColor(C.border[1], C.border[2], C.border[3], C.border[4])
    label:SetTextColor(C.text[1], C.text[2], C.text[3], 1)
  end)
  return button
end

local function OpenOptions()
  InitDB()
  if not options then return end
  SyncOptions()
  options:Show()
end

local function BuildOptions()
  options = CreateFrame("Frame", "PartyQuestsOptions", UIParent, "BackdropTemplate")
  options:SetSize(360, 502)
  options:SetPoint("CENTER")
  options:SetFrameStrata("DIALOG")
  options:EnableMouse(true)
  options:SetClampedToScreen(true)
  options:Hide()
  Paint(options, C.panel, C.border)
  if UISpecialFrames then
    local listed = false
    for i = 1, #UISpecialFrames do
      if UISpecialFrames[i] == "PartyQuestsOptions" then listed = true break end
    end
    if not listed then tinsert(UISpecialFrames, "PartyQuestsOptions") end
  end

  local title = options:CreateFontString(nil, "OVERLAY")
  title:SetPoint("TOPLEFT", 16, -14)
  Font(title, 16, C.gold, true)
  title:SetText("Party Quests")

  local note = options:CreateFontString(nil, "OVERLAY")
  note:SetPoint("TOPLEFT", 16, -36)
  note:SetPoint("RIGHT", -16, 0)
  note:SetJustifyH("LEFT")
  Font(note, 11, C.muted, false)
  note:SetText("Each party member is a column. They need this addon too.")

  options.showCheck = Check(options, "Show the tracker", "The window is on screen when you log in.", -64, function(on)
    db.shown = on
    if on then frame:Show() else frame:Hide() end
  end)
  options.sharedCheck = Check(options, "Only quests shared with the party", "List a quest when at least two of you are on it.", -96, function(on)
    db.onlyShared = on
    ScheduleRefresh()
  end)
  options.finishedCheck = Check(options, "Hide finished objectives", "Hide an objective only after every person in this window has finished it.", -128, function(on)
    db.hideFinished = on
    ScheduleRefresh()
  end)
  options.lockCheck = Check(options, "Lock position", "Stop moving and resizing the window.", -160, function(on)
    db.locked = on
    SyncGrip()
  end)
  options.blizzardCheck = Check(options, "Hide the Blizzard tracker", "Hide the default quest tracker so this window is the one on screen.", -192, function(on)
    db.hideBlizzard = on
    if on then ApplyBlizzardTracker() else RestoreBlizzardTracker() end
  end)
  options.zoneCheck = Check(options, "Group quests by zone", "Use the quest log's zone headers. Sorting and recent progress stay inside each zone.", -224, function(on)
    db.groupByZone = on
    ScheduleRefresh()
  end)

  local opacityLabel = options:CreateFontString(nil, "OVERLAY")
  opacityLabel:SetPoint("TOPLEFT", 16, -256)
  Font(opacityLabel, 13, C.text, false)
  opacityLabel:SetText("Opacity")
  local opacityValue = options:CreateFontString(nil, "OVERLAY")
  opacityValue:SetPoint("TOPRIGHT", -16, -256)
  Font(opacityValue, 13, C.gold, false)
  opacityValue:SetText("100%")
  local opacity = CreateFrame("Slider", nil, options, "BackdropTemplate")
  opacity:SetPoint("TOPLEFT", 16, -278)
  opacity:SetSize(328, 14)
  opacity:SetOrientation("HORIZONTAL")
  opacity:SetMinMaxValues(20, 100)
  opacity:SetValueStep(1)
  if opacity.SetObeyStepOnDrag then opacity:SetObeyStepOnDrag(true) end
  opacity:SetValue(100)
  local track = opacity:CreateTexture(nil, "BACKGROUND")
  track:SetTexture(UI.white)
  track:SetVertexColor(C.row[1], C.row[2], C.row[3], 1)
  track:SetPoint("LEFT")
  track:SetPoint("RIGHT")
  track:SetHeight(4)
  local thumb = opacity:CreateTexture(nil, "ARTWORK")
  thumb:SetTexture(UI.white)
  thumb:SetSize(12, 14)
  thumb:SetVertexColor(C.gold[1], C.gold[2], C.gold[3], 1)
  opacity:SetThumbTexture(thumb)
  opacity.valueText = opacityValue
  opacity:SetScript("OnValueChanged", function(self, value)
    local percent = math.floor(value + 0.5)
    if self.valueText then self.valueText:SetText(percent .. "%") end
    if self.setting or not db then return end
    db.opacity = percent
    ApplyOpacity()
    ScheduleRefresh()
  end)
  options.opacity = opacity

  local voiceTitle = options:CreateFontString(nil, "OVERLAY")
  voiceTitle:SetPoint("TOPLEFT", 16, -304)
  Font(voiceTitle, 13, C.gold, false)
  voiceTitle:SetText("Play button")
  options.voice = options:CreateFontString(nil, "OVERLAY")
  options.voice:SetPoint("TOPLEFT", 16, -324)
  options.voice:SetPoint("RIGHT", -16, 0)
  options.voice:SetJustifyH("LEFT")
  options.voice:SetWordWrap(true)
  if options.voice.SetSpacing then options.voice:SetSpacing(2) end
  Font(options.voice, 11, C.text, false)

  local reset = TextButton(options, "Reset position", 140)
  reset:SetPoint("BOTTOMLEFT", 16, 16)
  reset:SetScript("OnClick", function()
    ResetPlacement()
  end)
  local close = TextButton(options, "Close", 90)
  close:SetPoint("BOTTOMRIGHT", -16, 16)
  close:SetScript("OnClick", function() options:Hide() end)
  options:SetScript("OnShow", SyncOptions)
end

local function BuildFrame()
  frame = CreateFrame("Frame", "PartyQuestsFrame", UIParent, "BackdropTemplate")
  frame:SetSize(DEFAULTS.width, DEFAULTS.height)
  frame:SetFrameStrata("MEDIUM")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:SetResizable(true)
  if frame.SetResizeBounds then
    frame:SetResizeBounds(UI.minW, UI.minH, UI.maxW, UI.maxH)
  elseif frame.SetMinResize then
    frame:SetMinResize(UI.minW, UI.minH)
    if frame.SetMaxResize then frame:SetMaxResize(UI.maxW, UI.maxH) end
  end
  frame:EnableMouse(true)
  frame:Hide()
  Paint(frame, C.bg, C.border)

  local title = frame:CreateFontString(nil, "OVERLAY")
  title:SetPoint("TOPLEFT", 12, -7)
  title:SetJustifyH("LEFT")
  title:SetWordWrap(false)
  Font(title, 15, C.gold, true)
  title:SetText("Party Quests")

  local drag = CreateFrame("Button", nil, frame)
  drag:SetPoint("TOPLEFT", 0, 0)
  drag:SetPoint("TOPRIGHT", -74, 0)
  drag:SetHeight(UI.titleH)
  drag:RegisterForDrag("LeftButton")
  drag:RegisterForClicks("RightButtonUp")
  drag:SetScript("OnDragStart", function()
    if not db or db.locked then return end
    frame:StartMoving()
  end)
  drag:SetScript("OnDragStop", function()
    frame:StopMovingOrSizing()
    if db then SavePosition() end
  end)
  drag:SetScript("OnClick", function(_, button)
    if button == "RightButton" then OpenOptions() end
  end)
  drag:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:SetText("Party Quests", C.gold[1], C.gold[2], C.gold[3])
    local line = (db and db.locked) and "Locked. /partyquests to unlock." or "Drag to move. Drag the corner to resize. Right-click for options."
    GameTooltip:AddLine(line, C.text[1], C.text[2], C.text[3], true)
    GameTooltip:AddLine("Shift-click a quest to track or stop tracking.", C.muted[1], C.muted[2], C.muted[3], true)
    GameTooltip:Show()
  end)
  drag:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

  local close = CreateFrame("Button", nil, frame)
  close:SetPoint("TOPRIGHT", -4, -4)
  close:SetSize(20, 20)
  local closeText = close:CreateFontString(nil, "OVERLAY")
  closeText:SetPoint("CENTER", 0, 1)
  Font(closeText, 16, C.gold, false)
  closeText:SetText("x")
  close:SetScript("OnClick", function()
    if db then db.shown = false end
    frame:Hide()
    SyncOptions()
  end)
  close:SetScript("OnEnter", function() closeText:SetTextColor(C.text[1], C.text[2], C.text[3], 1) end)
  close:SetScript("OnLeave", function() closeText:SetTextColor(C.gold[1], C.gold[2], C.gold[3], 1) end)

  local sync = CreateFrame("Button", nil, frame)
  sync:SetSize(44, 18)
  sync:SetPoint("TOPRIGHT", -26, -5)
  local syncText = sync:CreateFontString(nil, "OVERLAY")
  syncText:SetPoint("CENTER")
  Font(syncText, 11, C.gold, false)
  syncText:SetText("Sync")
  sync:SetScript("OnClick", function()
    if not GroupChannel() then return end
    SendRaw("H")
    ScheduleSend(true)
    SendXP()
  end)
  sync:SetScript("OnEnter", function()
    syncText:SetTextColor(C.text[1], C.text[2], C.text[3], 1)
    if not GameTooltip then return end
    GameTooltip:SetOwner(sync, "ANCHOR_BOTTOM")
    GameTooltip:SetText("Sync", C.gold[1], C.gold[2], C.gold[3])
    GameTooltip:AddLine("Send your quests and ask the party for theirs. Updates still happen on their own.", C.text[1], C.text[2], C.text[3], true)
    GameTooltip:Show()
  end)
  sync:SetScript("OnLeave", function()
    syncText:SetTextColor(C.gold[1], C.gold[2], C.gold[3], 1)
    if GameTooltip then GameTooltip:Hide() end
  end)

  scroll = CreateFrame("ScrollFrame", "PartyQuestsScroll", frame, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 6, -(UI.titleH + UI.headH))
  scroll:SetPoint("BOTTOMRIGHT", -26, UI.footH)
  content = CreateFrame("Frame", nil, scroll)
  content:SetSize(20, 20)
  scroll:SetScrollChild(content)
  scroll:EnableMouseWheel(true)
  scroll:SetScript("OnMouseWheel", function(self, delta)
    local range = self:GetVerticalScrollRange() or 0
    local y = self:GetVerticalScroll() - delta * 36
    if y < 0 then y = 0 end
    if y > range then y = range end
    self:SetVerticalScroll(y)
  end)

  header = CreateFrame("Frame", nil, frame)
  header:SetHeight(UI.headH)
  header:SetPoint("BOTTOMLEFT", scroll, "TOPLEFT", 0, 0)
  header:SetPoint("BOTTOMRIGHT", scroll, "TOPRIGHT", 0, 0)
  local function SortButton(text, mode, tip, x, width)
    local button = CreateFrame("Button", nil, header)
    button:SetSize(width, 18)
    button:SetPoint("LEFT", header, "LEFT", x, 0)
    button.mode = mode
    local label = button:CreateFontString(nil, "OVERLAY")
    label:SetPoint("LEFT", button, "LEFT", 0, 0)
    label:SetWidth(width)
    label:SetJustifyH("LEFT")
    label:SetWordWrap(false)
    Font(label, 11, C.muted, false)
    label:SetText(text)
    button.label = label
    button:SetScript("OnClick", function()
      if sortMode == mode then
        sortMode = nil
        sortRank = nil
        if SyncSortButtons then SyncSortButtons() end
        ScheduleRefresh()
      else
        ApplySort(mode)
      end
    end)
    button:SetScript("OnEnter", function(self)
      Font(self.label, 11, C.gold, false)
      if not GameTooltip then return end
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:SetText(text, C.gold[1], C.gold[2], C.gold[3])
      GameTooltip:AddLine(tip, C.text[1], C.text[2], C.text[3], true)
      GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function(self)
      if SyncSortButtons then SyncSortButtons() end
      if GameTooltip then GameTooltip:Hide() end
    end)
    return button
  end

  header.sortLevel = SortButton(
    "Level", "level",
    "Session-only sort, low to high. Click again to restore log order.",
    UI.levelX, UI.nameX - UI.levelX - 2
  )
  header.sortLevel.label:ClearAllPoints()
  header.sortLevel.label:SetPoint("RIGHT", header.sortLevel, "LEFT", UI.levelW, 0)
  header.sortLevel.label:SetWidth(UI.levelW + UI.levelX)
  header.sortLevel.label:SetJustifyH("RIGHT")
  header.sortName = SortButton(
    "Name", "name",
    "Session-only sort, A to Z. Click again to restore log order.",
    UI.nameX, math.max(24, UI.labelW - UI.nameX - 2)
  )
  SyncSortButtons = function()
    local function paint(button)
      Font(button.label, 11, sortMode == button.mode and C.gold or C.muted, false)
    end
    paint(header.sortLevel)
    paint(header.sortName)
  end
  header.cols = {}
  for i = 1, UI.maxCols do
    local col = CreateFrame("Frame", nil, header)
    col:SetHeight(UI.headH)
    col.level = col:CreateFontString(nil, "OVERLAY")
    col.level:ClearAllPoints()
    col.level:SetPoint("TOPLEFT", 1, -1)
    col.level:SetWidth(24)
    col.level:SetJustifyH("RIGHT")
    col.level:SetWordWrap(false)
    Font(col.level, 11, C.muted, false)
    col.name = col:CreateFontString(nil, "OVERLAY")
    col.name:ClearAllPoints()
    col.name:SetPoint("TOPLEFT", col.level, "TOPRIGHT", 3, 0)
    col.name:SetPoint("TOPRIGHT", -1, -1)
    col.name:SetJustifyH("LEFT")
    col.name:SetWordWrap(false)
    Font(col.name, 11, C.gold, false)
    col.track = Solid(col, "BACKGROUND", C.xpBg)
    col.track:SetPoint("BOTTOMLEFT", 1, 3)
    col.track:SetSize(4, 5)
    col.pct = col:CreateFontString(nil, "OVERLAY")
    col.pct:SetPoint("BOTTOM", col.track, "TOP", 0, 2)
    col.pct:SetJustifyH("CENTER")
    col.pct:SetWordWrap(false)
    Font(col.pct, 9, C.text, false)
    col.fill = Solid(col, "ARTWORK", C.xp)
    col.fill:SetPoint("TOPLEFT", col.track, "TOPLEFT", 0, 0)
    col.fill:SetPoint("BOTTOMLEFT", col.track, "BOTTOMLEFT", 0, 0)
    col:EnableMouse(true)
    col:SetScript("OnEnter", function(self)
      if not self.tip or not GameTooltip then return end
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:SetText(self.tipTitle or "", C.gold[1], C.gold[2], C.gold[3])
      GameTooltip:AddLine(self.tip, C.text[1], C.text[2], C.text[3], true)
      GameTooltip:Show()
    end)
    col:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    header.cols[i] = col
  end
  local rule = Solid(header, "ARTWORK", C.border)
  rule:SetPoint("BOTTOMLEFT", 0, 0)
  rule:SetPoint("BOTTOMRIGHT", 0, 0)
  rule:SetHeight(1)

  footer = frame:CreateFontString(nil, "OVERLAY")
  footer:SetPoint("BOTTOMLEFT", 8, 3)
  footer:SetPoint("BOTTOMRIGHT", -22, 3)
  footer:SetJustifyH("LEFT")
  footer:SetWordWrap(false)
  Font(footer, 11, C.muted, false)

  grip = CreateFrame("Button", nil, frame)
  grip:SetSize(18, 18)
  grip:SetPoint("BOTTOMRIGHT", -2, 2)
  grip:SetFrameLevel(frame:GetFrameLevel() + 20)
  for i = 1, 3 do
    local line = Solid(grip, "OVERLAY", C.gold)
    line:SetSize(3 + i * 4, 1)
    line:SetPoint("BOTTOMRIGHT", -2, 2 + (i - 1) * 4)
  end
  grip:SetScript("OnMouseDown", function()
    if not db or db.locked then return end
    frame:StartSizing("BOTTOMRIGHT")
  end)
  grip:SetScript("OnMouseUp", function()
    frame:StopMovingOrSizing()
    SaveSize()
    ScheduleRefresh()
  end)
  grip:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOPRIGHT")
    GameTooltip:SetText("Resize", C.gold[1], C.gold[2], C.gold[3])
    GameTooltip:AddLine("Drag the corner to change the window size.", C.text[1], C.text[2], C.text[3], true)
    GameTooltip:Show()
  end)
  grip:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

  frame:SetScript("OnUpdate", function(_, elapsed)
    timerAccum = timerAccum + (elapsed or 0)
    if timerAccum < 0.25 or not timerSlots[1] then return end
    timerAccum = 0
    local now = GetTime()
    for i = 1, #timerSlots do
      local slot = timerSlots[i]
      if slot.cell then PaintClock(slot.cell, slot.expires - now) end
    end
  end)

  frame:SetScript("OnSizeChanged", function(self, w, h)
    if not db or not scroll then return end
    if self.partyQuestsW == w and self.partyQuestsH == h then return end
    self.partyQuestsW, self.partyQuestsH = w, h
    ScheduleRefresh()
  end)
  frame:SetScript("OnShow", function()
    SyncGrip()
    ScheduleRefresh()
  end)
end

local TRACKERS = {
  "ObjectiveTrackerFrame",
  "QuestObjectiveTracker",
  "CampaignQuestObjectiveTracker",
  "WorldQuestObjectiveTracker",
  "BonusObjectiveTracker",
  "AdventureObjectiveTracker",
  "QuestWatchFrame",
  "WatchFrame",
}

local function WatchTracker(tracker)
  if not tracker or tracker.partyQuestsHide or not tracker.HookScript then return end
  tracker.partyQuestsHide = true
  tracker:HookScript("OnShow", function(self)
    if db and db.hideBlizzard then self:Hide() end
  end)
end

local function ApplyBlizzardTracker()
  if not db or not db.hideBlizzard then return end
  for i = 1, #TRACKERS do
    local tracker = _G[TRACKERS[i]]
    if tracker then
      WatchTracker(tracker)
      if tracker.Hide then pcall(tracker.Hide, tracker) end
    end
  end
end

local function RestoreBlizzardTracker()
  for i = 1, #TRACKERS do
    local tracker = _G[TRACKERS[i]]
    if tracker and tracker.Show then pcall(tracker.Show, tracker) end
  end
  local parent = _G.ObjectiveTrackerFrame or _G.WatchFrame or _G.QuestWatchFrame
  if parent and parent.Update then pcall(parent.Update, parent) end
  if type(ObjectiveTracker_Update) == "function" then pcall(ObjectiveTracker_Update) end
  if type(QuestWatch_Update) == "function" then pcall(QuestWatch_Update) end
end

local function PlayerLevel()
  if playerLevelOverride and playerLevelOverride > 0 then return playerLevelOverride end
  local level = UnitLevel and UnitLevel("player")
  if type(level) == "number" and level > 0 then return level end
  return 1
end

local function GreenRange(playerLevel)
  if type(GetQuestGreenRange) == "function" then
    local ok, range = pcall(GetQuestGreenRange, playerLevel)
    if (not ok or type(range) ~= "number") then ok, range = pcall(GetQuestGreenRange) end
    if ok and type(range) == "number" and range >= 0 then return range end
  end
  if playerLevel <= 7 then return 5
  elseif playerLevel <= 9 then return 6
  elseif playerLevel <= 11 then return 7
  elseif playerLevel <= 15 then return 8
  elseif playerLevel <= 19 then return 9
  elseif playerLevel <= 29 then return 10
  elseif playerLevel <= 39 then return 11
  elseif playerLevel <= 44 then return 12
  elseif playerLevel <= 49 then return 13
  elseif playerLevel <= 54 then return 14
  elseif playerLevel <= 59 then return 15
  else return 16 + math.floor((playerLevel - 60) / 5) end
end

local function Mix(a, b)
  return { (a[1] + b[1]) * 0.5, (a[2] + b[2]) * 0.5, (a[3] + b[3]) * 0.5, 1 }
end

local DIFF = {
  gray = { 0.50, 0.50, 0.50, 1 },
  green = { 0.25, 0.75, 0.25, 1 },
  yellow = { 1.00, 0.82, 0.00, 1 },
  orange = { 1.00, 0.49, 0.24, 1 },
  red = { 1.00, 0.20, 0.20, 1 },
}
DIFF.grayGreen = Mix(DIFF.gray, DIFF.green)
DIFF.greenYellow = Mix(DIFF.green, DIFF.yellow)
DIFF.yellowOrange = Mix(DIFF.yellow, DIFF.orange)
DIFF.orangeRed = Mix(DIFF.orange, DIFF.red)

-- One blended step between each of the usual quest colors, so a level
-- change never jumps the whole way from gray to green, or yellow to orange.
local function DifficultyColor(questLevel)
  if type(questLevel) ~= "number" or questLevel <= 0 then return nil end
  local diff = questLevel - PlayerLevel()
  local green = GreenRange(PlayerLevel())
  if green < 1 then green = 1 end
  if diff >= 6 then return DIFF.red end
  if diff >= 5 then return DIFF.orangeRed end
  if diff >= 4 then return DIFF.orange end
  if diff >= 3 then return DIFF.yellowOrange end
  if diff >= -1 then return DIFF.yellow end
  if diff >= -2 then return DIFF.greenYellow end
  if diff > -green then return DIFF.green end
  if diff >= -green then return DIFF.grayGreen end
  return DIFF.gray
end

function ScheduleRefresh()
  if refreshScheduled then return end
  refreshScheduled = true
  After(0.12, function()
    refreshScheduled = false
    Refresh()
  end)
end

function Refresh()
  if not db then InitDB() end
  ReadMine()
  ApplyBlizzardTracker()
  local roster = Roster()
  Prune(roster)
  PruneUntracked(roster)
  NoteProgress()
  PullPartyProgress(roster)
  if not frame:IsShown() then
    timerSlots = {}
    return
  end
  timerSlots = {}
  ApplyOpacity()

  local cols = #roster
  if cols < 1 then cols = 1 end
  local labelW, colW, width = Metrics(cols)

  local nameColW = math.max(24, labelW - UI.nameX - 2)
  header.sortName:SetWidth(nameColW)
  header.sortName.label:SetWidth(nameColW)
  for i = 1, UI.maxCols do
    local col = header.cols[i]
    local person = roster[i]
    if person then
      col:Show()
      col:ClearAllPoints()
      col:SetPoint("TOPLEFT", header, "TOPLEFT", labelW + (i - 1) * colW, 0)
      col:SetWidth(math.max(20, colW - 2))
      local level, pct, maxed, xp, xpMax = nil, nil, false, nil, nil
      if person.unit == "player" then
        level, pct, maxed, xp, xpMax = PlayerProgress()
      else
        local data = FindMember(person)
        local unitLevel = UnitNumber(UnitLevel, person.unit)
        if unitLevel and unitLevel > 0 then level = unitLevel end
        if data and type(data.xpLevel) == "number" and data.xpLevel > 0 then level = data.xpLevel end
        if data and data.xpMaxed then maxed = true pct = 1 end
        if not maxed and data and type(data.xp) == "number" and type(data.xpMax) == "number" and data.xpMax > 0 then
          pct = math.max(0, math.min(1, data.xp / data.xpMax))
          xp, xpMax = data.xp, data.xpMax
        end
        local cap
        if type(GetMaxPlayerLevel) == "function" then
          local ok, value = pcall(GetMaxPlayerLevel)
          if ok and type(value) == "number" then cap = value end
        end
        if level and cap and level >= cap then maxed, pct = true, 1 end
      end
      Font(col.name, 11, ClassColor(person), false)
      col.name:SetText(person.short)
      Font(col.level, 11, DifficultyColor(level) or C.muted, false)
      col.level:SetText(level and tostring(level) or "")
      local barW = math.max(4, col:GetWidth() - 2)
      col.track:SetWidth(barW)
      local known = maxed or pct ~= nil
      if known then
        local fillW = barW * (maxed and 1 or pct)
        if fillW < 1 then
          col.fill:Hide()
        else
          col.fill:Show()
          col.fill:SetWidth(fillW)
        end
        Font(col.pct, 9, C.text, false)
        col.pct:SetText(maxed and "Max" or (math.floor(pct * 100 + 0.5) .. "%"))
      else
        col.fill:Hide()
        Font(col.pct, 9, C.dim, false)
        col.pct:SetText("")
      end
      col.tipTitle = person.short .. (level and ("  " .. level) or "")
      if maxed then
        col.tip = "Max level"
      elseif xp and xpMax and xpMax > 0 then
        col.tip = xp .. " / " .. xpMax .. " XP"
      else
        col.tip = "Experience shows once their addon reports it."
      end
    else
      col:Hide()
    end
  end

  content:SetWidth(width)

  local y, used, alt = 0, 0, false
  local function nextRow(height)
    used = used + 1
    local row = rows[used]
    if not row then
      row = AcquireRow()
      rows[used] = row
    end
    row:Show()
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
    row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
    row.action = nil
    row.zoneName = nil
    row.questID = nil
    if row.play then
      row.play:Hide()
      row.play.questID = nil
    end
    if row.item then row.item.held = true end
    row:SetAlpha(1)
    row:EnableMouse(true)
    if row.level then
      row.level:Hide()
      row.level:SetText("")
    end
    row.label:ClearAllPoints()
    row.label:SetPoint("LEFT", row, "LEFT", 6, 0)
    row.label:SetJustifyH("LEFT")
    row.label:SetJustifyV("MIDDLE")
    row.label:SetWordWrap(false)
    if row.label.SetNonSpaceWrap then row.label:SetNonSpaceWrap(false) end
    for i = 1, UI.maxCols do
      row.cells[i]:SetJustifyV("MIDDLE")
      row.cells[i]:SetWordWrap(false)
    end
    row:SetHeight(height)
    y = y + height
    return row
  end

  local function paintQuest(questID)
    local title, level, mineQuest, haveMine = QuestPresentation(questID, roster)
    local row = nextRow(20)
    row.action = "quest"
    row.questID = questID
    row.span = true
    row.base = C.quest
    Tint(row.bg, C.quest)
    local titleColor = DifficultyColor(level) or (haveMine and C.gold or C.goldDim)
    local levelText = (level and level > 0) and tostring(level) or ""
    row.level:Show()
    row.level:ClearAllPoints()
    row.level:SetPoint("LEFT", row, "LEFT", UI.levelX, 0)
    row.level:SetWidth(UI.levelW)
    Font(row.level, 12, titleColor, false)
    row.level:SetText(levelText)
    local nameX = UI.nameX
    local itemInfo = SpecialItem(questID, mineQuest and mineQuest.complete)
    if ShowQuestItem(row, questID, itemInfo) then
      nameX = UI.nameX + UI.itemSize + UI.itemGap
    end
    row.label:ClearAllPoints()
    row.label:SetPoint("LEFT", row, "LEFT", nameX, 0)
    Font(row.label, 12, titleColor, false)
    row.label:SetText(title)
    local names = {}
    for i = 1, #roster do
      local quest, data = QuestBy(roster[i], questID)
      if quest then
        local who = roster[i].short
        if quest.complete then who = who .. " (ready)" end
        names[#names + 1] = who
      elseif roster[i].unit ~= "player" and data and data.tip and data.tip.on[questID] then
        names[#names + 1] = roster[i].short
      end
    end
    local hint = IsUntracked(questID) and "Shift-click to track." or "Shift-click to stop tracking."
    if haveMine then
      hint = "Click to open in the quest log.\nRight-click for quest actions.\n" .. hint
    else
      hint = "Right-click to request this quest.\n" .. hint
    end
    row.tipTitle = levelText ~= "" and (levelText .. "  " .. title) or title
    row.tipBody = #names > 0 and (table.concat(names, ", ") .. "\n" .. hint) or hint
    if mineQuest and mineQuest.failed then
      row.tipBody = "Failed\n" .. row.tipBody
    end
    local clocks, anyClock = {}, false
    for i = 1, #roster do
      local left = TimeLeft(QuestBy(roster[i], questID))
      if left then
        clocks[i] = left
        anyClock = true
      end
    end
    if anyClock then
      row.span = false
      PlaceColumns(row, #roster, nil, labelW, colW)
      local lines = {}
      local now = GetTime()
      for i = 1, #roster do
        local left = clocks[i]
        local cell = row.cells[i]
        if left then
          PaintClock(cell, left)
          timerSlots[#timerSlots + 1] = { cell = cell, expires = now + left }
          lines[#lines + 1] = roster[i].short .. "  time left " .. FormatClock(left)
        else
          cell:SetText("")
        end
      end
      if lines[1] then row.tipBody = table.concat(lines, "\n") .. "\n" .. row.tipBody end
    else
      PlaceColumns(row, 0, width - 8, labelW, colW)
    end
    local nameLimit = labelW - 2
    local voiced = SpokenStories() and Spoken:HasStory("quest", questID)
    if voiced and DressPlay(EnsurePlay(row)) then
      local play = row.play
      play.questID = questID
      play:ClearAllPoints()
      play:SetPoint("RIGHT", row, "RIGHT", -4, 0)
      play:Show()
      PlayGlyph(play)
      local playLeft = width - 22
      if playLeft < nameLimit then nameLimit = playLeft end
    end
    row.label:SetWidth(math.max(24, nameLimit - nameX))

    local objectives = ObjectiveRows(questID, roster)
    for o = 1, #objectives do
      local info = objectives[o]
      alt = not alt
      local objRow = nextRow(18)
      objRow.questID = questID
      objRow.span = false
      objRow.base = alt and C.rowAlt or C.row
      Tint(objRow.bg, objRow.base)
      objRow.label:SetJustifyH("LEFT")
      objRow.label:SetJustifyV("MIDDLE")
      objRow.label:SetWordWrap(true)
      if objRow.label.SetNonSpaceWrap then objRow.label:SetNonSpaceWrap(true) end
      Font(objRow.label, 12, C.text, false)
      local bits = {}
      for c = 1, #roster do
        local text, color, note = Cell(roster[c], questID, info)
        local cell = objRow.cells[c]
        cell:SetText(text)
        cell:SetTextColor(color[1], color[2], color[3], color[4] or 1)
        if text == "" then
          bits[#bits + 1] = roster[c].short .. ": " .. (note or "")
        else
          bits[#bits + 1] = roster[c].short .. ": " .. text
          if note then bits[#bits + 1] = note end
        end
      end
      objRow.tipTitle = info.label or "Objective"
      objRow.tipBody = table.concat(bits, "\n")
      PlaceColumns(objRow, #roster, nil, labelW, colW)
      local objW = math.max(24, labelW - UI.objX - 4)
      objRow.label:ClearAllPoints()
      objRow.label:SetPoint("LEFT", objRow, "LEFT", UI.objX, 0)
      objRow.label:SetWidth(objW)
      objRow.label:SetText(info.label or "Objective")
      local textH = objRow.label:GetStringHeight() or 0
      if textH < 1 then textH = objRow.label:GetHeight() or 0 end
      local lineH = (objRow.label.GetLineHeight and objRow.label:GetLineHeight()) or 0
      local wrapped = (lineH > 1 and textH > lineH * 1.5) or (lineH <= 1 and textH > 18)
      if wrapped then
        local rowH = math.ceil(textH + 4)
        if rowH < 18 then rowH = 18 end
        objRow:SetHeight(rowH)
        y = y + (rowH - 18)
        objRow.label:SetJustifyV("TOP")
        objRow.label:ClearAllPoints()
        objRow.label:SetPoint("TOPLEFT", objRow, "TOPLEFT", UI.objX, -2)
        for c = 1, #roster do
          local cell = objRow.cells[c]
          cell:SetJustifyV("TOP")
          cell:ClearAllPoints()
          cell:SetPoint("TOPLEFT", objRow, "TOPLEFT", labelW + (c - 1) * colW, -2)
          cell:SetWidth(math.max(20, colW - 2))
        end
      end
    end
  end

  local zoneByQuest, zoneOrder, zoneSeen = {}, {}, {}
  local function rememberZone(name)
    if type(name) ~= "string" or name == "" then return "Other" end
    if issecretvalue and issecretvalue(name) then return "Other" end
    if not zoneSeen[name] and name ~= "Other" then
      zoneSeen[name] = true
      zoneOrder[#zoneOrder + 1] = name
    end
    return name
  end
  local function zoneOf(questID)
    if zoneByQuest[questID] then return zoneByQuest[questID] end
    local name
    if C_QuestLog and C_QuestLog.GetNextWaypoint and C_Map and C_Map.GetMapInfo then
      local ok, map = pcall(C_QuestLog.GetNextWaypoint, questID)
      if ok and type(map) == "number" then
        local mok, info = pcall(C_Map.GetMapInfo, map)
        if mok and type(info) == "table" and type(info.name) == "string" then name = info.name end
      end
    end
    name = rememberZone(name)
    zoneByQuest[questID] = name
    return name
  end
  if C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo then
    local current
    local n = C_QuestLog.GetNumQuestLogEntries() or 0
    for index = 1, n do
      local ok, info = pcall(C_QuestLog.GetInfo, index)
      if ok and type(info) == "table" then
        if info.isHeader then
          if type(info.title) == "string" and info.title ~= "" and not (issecretvalue and issecretvalue(info.title)) then
            current = info.title
          end
        elseif type(info.questID) == "number" and info.questID > 0 then
          zoneByQuest[info.questID] = rememberZone(current)
        end
      end
    end
  end

  local function paintZone(name, count)
    local closed = db.zonesCollapsed and db.zonesCollapsed[name]
    local row = nextRow(18)
    row.action = "toggle-zone"
    row.zoneName = name
    row.span = true
    row.base = C.panel
    Tint(row.bg, C.panel)
    Font(row.label, 12, C.gold, false)
    local mark = closed and "+" or "-"
    row.label:SetText(mark .. "  " .. name .. " (" .. count .. ")")
    row.tipTitle = name
    row.tipBody = closed and "Click to expand." or "Click to collapse."
    PlaceColumns(row, 0, width - 8, labelW, colW)
    return not closed
  end

  local function paintGrouped(list)
    if not (db and db.groupByZone) then
      for i = 1, #list do paintQuest(list[i]) end
      return
    end
    local buckets = {}
    for i = 1, #list do
      local id = list[i]
      local zone = zoneOf(id)
      buckets[zone] = buckets[zone] or {}
      buckets[zone][#buckets[zone] + 1] = id
    end
    local shown = {}
    local function paintBucket(zone)
      local quests = buckets[zone]
      if not quests or not quests[1] or shown[zone] then return end
      shown[zone] = true
      if paintZone(zone, #quests) then
        for q = 1, #quests do paintQuest(quests[q]) end
      end
    end
    for i = 1, #zoneOrder do paintBucket(zoneOrder[i]) end
    paintBucket("Other")
    for zone in pairs(buckets) do paintBucket(zone) end
  end

  local tracked, parked = SplitQuests(roster)
  if #tracked == 0 and #parked == 0 then
    local row = nextRow(28)
    row.span = true
    row.base = C.bg
    Tint(row.bg, C.bg)
    Font(row.label, 12, C.muted, false)
    local empty = "No quests in your log."
    if #roster >= 2 and AnyPeerSeen(roster) and db.onlyShared then
      empty = "No quests in common with the party."
    elseif #roster >= 2 and AnyPeerSeen(roster) then
      empty = "No quests in the party."
    end
    row.label:SetText(empty)
    row.tipTitle, row.tipBody = nil, nil
    PlaceColumns(row, 0, width - 8, labelW, colW)
  end

  paintGrouped(tracked)

  if #parked > 0 then
    local row = nextRow(20)
    row.action = "toggle-untracked"
    row.span = true
    row.base = C.panel
    Tint(row.bg, C.panel)
    Font(row.label, 12, C.gold, false)
    local mark = db.untrackedOpen and "-" or "+"
    row.label:SetText(mark .. "  Untracked (" .. #parked .. ")")
    row.tipTitle = "Untracked"
    row.tipBody = db.untrackedOpen and "Click to collapse." or "Click to expand."
    PlaceColumns(row, 0, width - 8, labelW, colW)
    if db.untrackedOpen then paintGrouped(parked) end
  end

  SweepQuestItems()
  for i = used + 1, #rows do
    local extra = rows[i]
    if extra.item and ItemLocked() then
      extra:SetAlpha(0)
      extra:EnableMouse(false)
      ParkQuestItem(extra.item)
      secureDirty = true
    else
      extra:SetAlpha(1)
      extra:Hide()
    end
  end
  content:SetHeight(math.max(1, y))
  footer:SetText(StatusText(roster))

  After(0, function()
    if not scroll then return end
    local range = scroll:GetVerticalScrollRange() or 0
    if scroll:GetVerticalScroll() > range then scroll:SetVerticalScroll(range) end
    local bar = _G.PartyQuestsScrollScrollBar
    if bar then
      pcall(function()
        if range > 1 then bar:Show() else bar:Hide() end
      end)
    end
  end)
end

BuildFrame()
BuildOptions()

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
events:RegisterEvent("QUEST_LOG_UPDATE")
events:RegisterEvent("QUEST_WATCH_LIST_CHANGED")
events:RegisterEvent("QUEST_ACCEPTED")
events:RegisterEvent("QUEST_REMOVED")
events:RegisterEvent("UNIT_QUEST_LOG_CHANGED")
events:RegisterEvent("CHAT_MSG_ADDON")
events:RegisterEvent("PLAYER_LEVEL_UP")
events:RegisterEvent("PLAYER_XP_UPDATE")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:SetScript("OnEvent", function(_, event, a, b, c, d)
  if event == "ADDON_LOADED" then
    if a == "PartyQuests" then
      InitDB()
      ApplyPosition()
      ApplySize()
      RegisterPrefix()
      WatchSpoken()
    elseif a == "Spoken" or a == "Spoken_Quests" then
      WatchSpoken()
      ScheduleRefresh()
    elseif db and db.hideBlizzard then
      ApplyBlizzardTracker()
    end
  elseif event == "PLAYER_LOGIN" then
    InitDB()
    RegisterPrefix()
    ApplyPosition()
    ApplySize()
    lastGroupSize = (GetNumGroupMembers and GetNumGroupMembers()) or 0
    if db.shown then frame:Show() end
    WatchSpoken()
    ScheduleRefresh()
    if GroupChannel() then ScheduleHello() end
    After(1, ApplyBlizzardTracker)
  elseif event == "PLAYER_ENTERING_WORLD" then
    ScheduleRefresh()
    if GroupChannel() then ScheduleHello() end
    After(1, ApplyBlizzardTracker)
  elseif event == "GROUP_ROSTER_UPDATE" then
    OnRoster()
  elseif event == "PLAYER_LEVEL_UP" then
    playerLevelOverride = tonumber(a)
    lastXPWire = nil
    ScheduleRefresh()
    SendXP()
    After(1, function()
      playerLevelOverride = nil
      lastXPWire = nil
      ScheduleRefresh()
      SendXP()
    end)
  elseif event == "PLAYER_XP_UPDATE" then
    ScheduleRefresh()
    SendXP()
  elseif event == "UNIT_QUEST_LOG_CHANGED" then
    if a == "player" then
      OnLogChanged()
    elseif type(a) == "string" and (a:match("^party%d+$") or a:match("^raid%d+$")) then
      ScheduleRefresh()
    end
  elseif event == "CHAT_MSG_ADDON" then
    OnAddon(a, b, c, d)
  elseif event == "PLAYER_REGEN_ENABLED" then
    if secureDirty then
      secureDirty = false
      ScheduleRefresh()
    end
  else
    OnLogChanged()
  end
end)

SLASH_PARTYQUESTS1 = "/partyquests"
SLASH_PARTYQUESTS2 = "/pq"
SlashCmdList.PARTYQUESTS = function(msg)
  InitDB()
  msg = Trim((msg or ""):lower())
  if msg == "show" then
    db.shown = true
    frame:Show()
    SyncOptions()
  elseif msg == "hide" then
    db.shown = false
    frame:Hide()
    SyncOptions()
  elseif msg == "lock" then
    db.locked = not db.locked
    SyncGrip()
    SyncOptions()
  elseif msg == "reset" then
    ResetPlacement()
  else
    OpenOptions()
  end
end
