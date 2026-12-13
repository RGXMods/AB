--=====================================================================================
-- RGX | Annoyance Blocker (AB) — an ad blocker for World of Warcraft.
--
-- Less noise. More gameplay. Successor to RGXBlocks; the duel / party-invite /
-- friend-request / shared-quest decline patterns descend from Leatrix Plus via
-- RGXQoL/RGXBlocks (see README attribution). Everything here only ever
-- *declines* or *hides*; AB never accepts an invite, trade, quest, dialog or
-- any other gameplay action on the player's behalf, and never suppresses
-- security warnings.
--
-- Safety model:
-- - Every blocker defaults OFF. The section master switches default OFF too.
-- - Trusted-player exceptions (friends / guild) fail OPEN when identity
--   cannot be established, unless the explicit "block all" exception is on.
-- - Chat filtering uses ChatFrameUtil message filters (discard-only) and is
--   conditional on the client delivering accessible payloads; under chat
--   messaging lockdown the wrapper simply skips our callback.
-- - Native-backed settings (guild auto-decline, profanity filter, selected
--   sound CVars) remember the player's prior value and restore it when the
--   option is turned off. AB never blanket-restores settings it did not set.
--
-- API evidence (pinned Gethe/wow-ui-source Forever @ 733304ddcbc8d5253be566457fd2e95f59985d76,
-- build 1.60.1.71346; Retail @ 80b603e11a77, Classic Era @ 7ad9be457306):
-- - DUEL_REQUESTED / DUEL_TO_THE_DEATH_REQUESTED payload {playerName}:
--   DuelInfoDocumentation.lua. CancelDuel is a native global (GlobalAPI dump).
-- - PARTY_INVITE_REQUEST payload {name, isTank, isHealer, isDamage,
--   isNativeRealm, isCrossShard, allowMultipleRoles, inviterGUID,
--   questSessionActive}: PartyInfoDocumentation.lua — inviterGUID is arg 8.
--   DeclineGroup is a native global.
-- - GUILD_INVITE_REQUEST {inviter, guildName, ...}: GuildInfoDocumentation.lua.
--   Native SetAutoDeclineGuildInvites/GetAutoDeclineGuildInvites:
--   PlayerScriptDocumentation.lua.
-- - TRADE_SHOW (no payload): TradeInfoDocumentation.lua. CancelTrade native.
-- - READY_CHECK {initiatorName, readyCheckTimeLeft}: PartyInfoDocumentation.lua.
--   C_PartyInfo.ConfirmReadyCheck native (GlobalAPI dump).
-- - CINEMATIC_START {canBeCancelled}: CinematicDocumentation.lua; StopCinematic
--   native there. PLAY_MOVIE -> MovieFrame:FinishMovie (MovieFrame.lua mixin).
-- - ChatFrameUtil.AddMessageEventFilter passes 14 args; lineID is arg 11 and
--   NeverSecret on Retail/Forever (ChatFrameFilters.lua, ChatInfoDocumentation).
-- - BNGetNumFriendInvites/BNGetFriendInviteInfo/BNDeclineFriendInvite are
--   native globals (GlobalAPI dump); C_BattleNet.GetFriendInviteInfo mirrors.
-- - Localized literals are taken from the running client's globals
--   (ERR_FRIEND_ONLINE_SS etc., consumed by Blizzard ChatFrameOverrides.lua);
--   a missing global disables that one rule instead of guessing English.
--=====================================================================================

local _, addonNS = ...
addonNS = addonNS or {}

local RGX = _G.RGXFramework
if type(RGX) ~= "table" or type(RGX.RequireContract) ~= "function" then
    error("AB requires RGX-Framework 2.17.7 or newer with the RGX contract compatibility handshake. Update RGX-Framework.", 0)
end
RGX:RequireContract("AB", 1, "2.17.7")

--------------------------------------------------------------------------------
-- Pure logic (no WoW calls: offline-testable)
--------------------------------------------------------------------------------

local ABLogic = addonNS.ABLogic or {}
addonNS.ABLogic = ABLogic

-- Section registry. `primary` is enabled automatically when a section is
-- turned on from the home grid so a right-click visibly does something.
ABLogic.SECTIONS = {
    {
        key = "duels", title = "Duels", master = "duelsOn", primary = "blockDuels",
        icon = "Interface\\Icons\\INV_Sword_04",
        blurb = "Stop duel requests before they interrupt you. Friends and guild members are exempt unless you turn on Block all.",
        options = {
            { key = "blockDuels", label = "Decline duel requests", desc = "Cancels incoming duel and duel-to-the-death requests." },
        },
    },
    {
        key = "groups", title = "Groups", master = "groupsOn", primary = "blockPartyInvites",
        icon = "Interface\\Icons\\INV_Misc_GroupLooking",
        blurb = "Control who can pull you into a group. Trusted-player exceptions live on the Social page.",
        options = {
            { key = "blockPartyInvites", label = "Decline party and raid invites", desc = "Declines group invitations from players who are not trusted." },
            { key = "autoDeclineGuildInvites", label = "Auto-decline guild invitations", desc = "Uses Blizzard's native guild-invite auto-decline. Your previous setting is restored when you turn this off." },
        },
    },
    {
        key = "social", title = "Social", master = "socialOn", primary = "blockFriendRequests",
        icon = "Interface\\Icons\\INV_Misc_Horn_01",
        blurb = "Friend requests, trade windows and quest shares from strangers.",
        options = {
            { key = "blockFriendRequests", label = "Decline Battle.net friend requests", desc = "Automatically declines incoming Battle.net friend invitations." },
            { key = "blockTradeRequests", label = "Cancel trade windows", desc = "Closes trade windows opened by untrusted players. Your own trades with untrusted players close too — add them as friends first." },
            { key = "blockSharedQuests", label = "Decline shared quests from strangers", desc = "Declines quest shares offered by party or raid members who are not trusted." },
        },
    },
    {
        key = "chat", title = "Chat", master = "chatOn", primary = "dedupeRepeats",
        icon = "Interface\\Icons\\INV_Misc_Note_01",
        blurb = "Quiet repeated spam and sorting-room noise without touching real conversation.",
        options = {
            { key = "dedupeRepeats", label = "Hide repeated messages", desc = "Within a few seconds, identical lines from the same sender in the same channel appear once." },
            { key = "hideFriendSpam", label = "Hide friend online/offline messages", desc = "Hides system lines announcing friends signing on and off, in your client's language." },
            { key = "profanityFilter", label = "Use Blizzard's profanity filter", desc = "Turns the built-in profanity filter on. Your previous setting is restored when you turn this off." },
        },
    },
    {
        key = "popups", title = "Popups", master = "popupsOn", primary = "declineReadyChecks",
        icon = "Interface\\Icons\\INV_Misc_QuestionMark",
        blurb = "Precise suppression of specific interrupts only. Invite popups are handled instantly by the Duels, Groups and Social sections.",
        options = {
            { key = "declineReadyChecks", label = "Decline ready checks automatically", desc = "Answers every ready check with \"not ready\" and closes the popup. Do not enable this while leading a group." },
        },
    },
    {
        key = "alerts", title = "Alerts", master = "alertsOn", primary = "hideBossEmotes",
        icon = "Interface\\Icons\\INV_Misc_Bell_01",
        blurb = "Hide loud text channels. Center-screen raid warnings from your raid leader are separate and are never touched.",
        options = {
            { key = "hideBossEmotes", label = "Hide boss emote text", desc = "Hides monster and boss emote lines in chat." },
            { key = "hideRaidWarnings", label = "Hide raid-warning chat text", desc = "Hides raid-warning lines in the chat frame only." },
        },
    },
    {
        key = "movies", title = "Movies", master = "moviesOn", primary = "skipCinematics",
        icon = "Interface\\Icons\\INV_Misc_Film_01",
        blurb = "Skip what you have already seen. Cinematics the game will not let you cancel are left alone.",
        options = {
            { key = "skipCinematics", label = "Skip in-game cinematics", desc = "Stops cinematics immediately when the game marks them cancellable." },
            { key = "skipMovies", label = "Skip full-screen movies", desc = "Finishes movie playback as soon as it starts." },
        },
    },
    {
        key = "sounds", title = "Sounds", master = "soundsOn", primary = "mutePetSounds",
        icon = "Interface\\Icons\\Spell_Holy_Silence",
        blurb = "Uses Blizzard's own sound settings. Previous values are restored when an option is turned off.",
        options = {
            { key = "mutePetSounds", label = "Mute pet sounds", desc = "Turns off companion and battle pet sounds (Sound_EnablePetSounds)." },
            { key = "muteEmoteSounds", label = "Mute emote sounds", desc = "Turns off voiced emote sounds (Sound_EnableEmoteSounds)." },
            { key = "muteErrorSpeech", label = "Mute error speech", desc = "Turns off spoken error lines (Sound_EnableErrorSpeech)." },
            { key = "mutePingSounds", label = "Mute ping sounds", desc = "Turns off ping alert sounds where the option exists (Retail and Forever)." },
        },
    },
}

ABLogic.SECTION_BY_KEY = {}
for _, section in ipairs(ABLogic.SECTIONS) do
    ABLogic.SECTION_BY_KEY[section.key] = section
end

local function trim(text)
    return (string.gsub(text or "", "^%s+", ""):gsub("%s+$", ""))
end
ABLogic.Trim = trim

-- "DonnieDice-Realm" -> "donniedice"; nil-safe.
function ABLogic.NormalizeName(name)
    if type(name) ~= "string" or name == "" then return nil end
    local plain = string.match(name, "^[^-]*") or name
    plain = trim(plain)
    if plain == "" then return nil end
    return string.lower(plain)
end

-- Trusted-player decision. friends/guild are normalized-name sets, or nil when
-- that identity source is unavailable. Unavailable identity fails OPEN
-- (trusted) for the enabled exception types, unless blockAll is on.
function ABLogic.IsTrusted(name, friends, guild, trustFriends, trustGuild, blockAll)
    if blockAll then return false end
    if not trustFriends and not trustGuild then return false end
    local normalized = ABLogic.NormalizeName(name)
    if not normalized then return true end -- cannot identify: fail open
    local checked = false
    if trustFriends then
        if friends == nil then return true end -- identity unavailable: fail open
        checked = true
        if friends[normalized] then return true end
    end
    if trustGuild then
        if guild == nil then return true end
        checked = true
        if guild[normalized] then return true end
    end
    if not checked then return true end
    return false
end

-- Build an anchored Lua pattern from a localized %s template. Handles %s and
-- %N$s positional placeholders in any order, plus %% literals. Returns nil
-- when the template has no placeholder (rule stays inactive).
function ABLogic.TemplatePattern(template)
    if type(template) ~= "string" or template == "" then return nil end
    local magic = { ["^"] = true, ["$"] = true, ["("] = true, [")"] = true, ["%"] = true,
        ["."] = true, ["["] = true, ["]"] = true, ["*"] = true, ["+"] = true, ["-"] = true, ["?"] = true }
    local out, found = { "^" }, false
    local i, n = 1, #template
    while i <= n do
        local c = string.sub(template, i, i)
        if c == "%" then
            local j = i + 1
            while j <= n and string.find(string.sub(template, j, j), "%d") do j = j + 1 end
            local after = string.sub(template, j, j)
            if after == "s" and (j > i + 1 or string.sub(template, i + 1, i + 1) == "s" or j > i + 1) then
                out[#out + 1] = "(.*)"
                found = true
                i = j + 1
            elseif string.sub(template, i + 1, i + 1) == "%" then
                out[#out + 1] = "%%"
                i = i + 2
            elseif after == "$" and string.sub(template, j + 1, j + 1) == "s" then
                out[#out + 1] = "(.*)"
                found = true
                i = j + 2
            else
                out[#out + 1] = "%%"
                i = i + 1
            end
        elseif magic[c] then
            out[#out + 1] = "%" .. c
            i = i + 1
        else
            out[#out + 1] = c
            i = i + 1
        end
    end
    if not found then return nil end
    out[#out + 1] = "$"
    return table.concat(out)
end

function ABLogic.MatchesTemplate(text, template)
    if type(text) ~= "string" then return false end
    local pattern = ABLogic.TemplatePattern(template)
    if not pattern then return false end
    return string.match(text, pattern) ~= nil
end

-- Repeated-message signature: event + normalized sender + channel + text.
-- Returns nil for incomplete payloads (caller allows the line).
function ABLogic.Signature(eventKey, sender, channel, text)
    if type(text) ~= "string" or type(sender) ~= "string" or sender == "" then return nil end
    local normalizedText = trim(string.lower(text)):gsub("%s+", " ")
    if normalizedText == "" then return nil end
    return table.concat({
        tostring(eventKey or "?"),
        ABLogic.NormalizeName(sender) or string.lower(sender),
        string.lower(tostring(channel or "")),
        normalizedText,
    }, "|")
end

-- Bounded same-line decision cache + repeat window.
-- Decision(state, lineID, signature, now, windowSeconds, allowedRepeats)
--   -> discard, isNewLine
-- The same lineID always replays the same decision in every chat frame;
-- identical *new* lines are allowed `allowedRepeats` times per window.
function ABLogic.NewDedupeState()
    return { lines = {}, sigs = {}, lineCount = 0 }
end

function ABLogic.DedupeDecision(state, lineID, signature, now, windowSeconds, allowedRepeats)
    if type(state) ~= "table" or not signature then return false, false end
    now = tonumber(now) or 0
    windowSeconds = tonumber(windowSeconds) or 4
    allowedRepeats = tonumber(allowedRepeats) or 1
    if lineID ~= nil and state.lines[lineID] ~= nil then
        return state.lines[lineID], false
    end
    local discard = false
    local entry = state.sigs[signature]
    if entry and (now - entry.t0) <= windowSeconds then
        entry.count = entry.count + 1
        discard = entry.count > allowedRepeats
    else
        state.sigs[signature] = { t0 = now, count = 1 }
        discard = allowedRepeats < 1
    end
    if lineID ~= nil then
        state.lines[lineID] = discard
        state.lineCount = (state.lineCount or 0) + 1
        if state.lineCount > 512 then
            state.lines = {}
            state.lines[lineID] = discard
            state.lineCount = 1
        end
    end
    -- Opportunistic pruning keeps the signature map bounded.
    local sigCount = 0
    for _ in pairs(state.sigs) do sigCount = sigCount + 1 end
    if sigCount > 256 then
        for key, value in pairs(state.sigs) do
            if (now - value.t0) > windowSeconds then state.sigs[key] = nil end
        end
    end
    return discard, true
end

--------------------------------------------------------------------------------
-- Addon declaration (RGX-Framework declarative contract)
--------------------------------------------------------------------------------

local OPTIONS_DEFAULTS = {
    enabled = true,
    duelsOn = false, groupsOn = false, socialOn = false, chatOn = false,
    popupsOn = false, alertsOn = false, moviesOn = false, soundsOn = false,
    blockDuels = false,
    blockPartyInvites = false, autoDeclineGuildInvites = false,
    blockFriendRequests = false, blockTradeRequests = false, blockSharedQuests = false,
    dedupeRepeats = false, hideFriendSpam = false, profanityFilter = false,
    declineReadyChecks = false,
    hideBossEmotes = false, hideRaidWarnings = false,
    skipCinematics = false, skipMovies = false,
    mutePetSounds = false, muteEmoteSounds = false, muteErrorSpeech = false, mutePingSounds = false,
    trustFriends = true, trustGuild = true, blockAll = false,
}

local function addonHandleSlash(self, msg)
    self:HandleSlash(msg)
end

local addon = RGXAddon "AB" {
    brand = "8B1538",
    slash = { "rgxab", handler = addonHandleSlash },
    minimap = false,
    title = "|cff8B1538RGX|r |cffffffff|| Annoyance Blocker|r",

    db = OPTIONS_DEFAULTS,

    onInit = function(self)
        self.ABLogic = ABLogic
        if type(self.db.stats) ~= "table" then
            self.db.stats = {
                duels = 0, partyInvites = 0, friendRequests = 0, trades = 0,
                sharedQuests = 0, readyChecks = 0, chatDuplicates = 0,
                friendSpam = 0, bossEmotes = 0, raidWarnings = 0,
                cinematics = 0, movies = 0,
            }
        end
        self._dedupe = ABLogic.NewDedupeState()
        self._countedLines = {}
        self._nativeApplied = {}
        self._friendOnlinePattern = nil
        self._friendOfflinePattern = nil

        self:BuildOptionsPanel()
        self:RegisterBlockerEvents()
        self:RegisterChatFilters()
        self:RegisterAltSlash()
        self:SyncAllNative()
        -- Sweep pending Battle.net invites once shortly after login.
        if self:OptionOn("social", "blockFriendRequests") then
            self:After(2, function() self:DeclinePendingFriendInvites() end)
        end
        if self.db.OnProfileChanged then
            self.db:OnProfileChanged(function()
                self:SyncAllNative()
                if self.panel then
                    self.panel:InvalidateAllTabs()
                    self.panel:Refresh()
                end
            end)
        end
    end,
}

addon.ABLogic = ABLogic

--------------------------------------------------------------------------------
-- WoW-facing helpers (all guarded)
--------------------------------------------------------------------------------

local function safeCall(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if not ok then return nil end
    return a, b
end

local function isSecret(value)
    return _G.issecretvalue and _G.issecretvalue(value) == true
end

local function safeText(value)
    if isSecret(value) then return nil end
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

local DEDUPE_EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_WHISPER", "CHAT_MSG_BN_WHISPER",
    "CHAT_MSG_CHANNEL", "CHAT_MSG_PARTY", "CHAT_MSG_RAID", "CHAT_MSG_GUILD",
    "CHAT_MSG_OFFICER", "CHAT_MSG_INSTANCE_CHAT",
}

function addon:SectionOn(sectionKey)
    local section = ABLogic.SECTION_BY_KEY[sectionKey]
    if not section or type(self.db) ~= "table" then return false end
    return self.db.enabled ~= false and self.db[section.master] == true
end

function addon:OptionOn(sectionKey, optionKey)
    return self:SectionOn(sectionKey) and self.db[optionKey] == true
end

function addon:Bump(statKey)
    if type(self.db) ~= "table" or type(self.db.stats) ~= "table" then return end
    self.db.stats[statKey] = (self.db.stats[statKey] or 0) + 1
end

-- Count a stat at most once per chat lineID across chat frames; lines
-- without an ID count once per call (bounded by prune).
function addon:BumpOnce(lineID, statKey)
    if lineID == nil then
        self:Bump(statKey)
        return
    end
    local seen = self._countedLines
    if seen[lineID] then return end
    seen[lineID] = true
    local count = 0
    for _ in pairs(seen) do count = count + 1 end
    if count > 512 then self._countedLines = { [lineID] = true } end
    self:Bump(statKey)
end

function addon:BuildTrustedSets(force)
    local now = (type(GetTime) == "function") and GetTime() or 0
    if not force and self._trustedSets and (now - (self._trustedSetsAt or 0)) < 5 then
        return self._trustedSets
    end
    local friends, guild = nil, nil

    local friendSet, anyFriendSource = {}, false
    if _G.C_FriendList and type(_G.C_FriendList.GetNumFriends) == "function"
        and type(_G.C_FriendList.GetFriendInfoByIndex) == "function" then
        anyFriendSource = true
        local ok, num = pcall(_G.C_FriendList.GetNumFriends)
        if ok and type(num) == "number" then
            for i = 1, num do
                local info = safeCall(_G.C_FriendList.GetFriendInfoByIndex, i)
                if type(info) == "table" then
                    local normalized = ABLogic.NormalizeName(safeText(info.name))
                    if normalized then friendSet[normalized] = true end
                end
            end
        end
    end
    -- Battle.net friends' WoW characters (guarded legacy-compatible path).
    if _G.C_BattleNet and type(_G.C_BattleNet.GetFriendNumGameAccounts) == "function" then
        local numFriends = safeCall(_G.C_BattleNet.GetNumBattleNetFriends)
            or safeCall(_G.BNGetNumFriends)
        if type(numFriends) == "number" and numFriends > 0 then
            anyFriendSource = true
            for i = 1, numFriends do
                local accounts = safeCall(_G.C_BattleNet.GetFriendNumGameAccounts, i)
                if type(accounts) == "number" then
                    for j = 1, accounts do
                        local info = safeCall(_G.C_BattleNet.GetFriendGameAccountInfo, i, j)
                        if type(info) == "table" and info.clientProgram == "WoW" then
                            local normalized = ABLogic.NormalizeName(safeText(info.characterName))
                            if normalized then friendSet[normalized] = true end
                        end
                    end
                end
            end
        end
    end
    if anyFriendSource then friends = friendSet end

    if type(_G.IsInGuild) == "function" and _G.IsInGuild()
        and type(_G.GetNumGuildMembers) == "function" and type(_G.GetGuildRosterInfo) == "function" then
        local guildSet = {}
        local total = safeCall(_G.GetNumGuildMembers)
        if type(total) == "number" then
            for i = 1, total do
                local name, _, _, _, _, _, _, _, online, _, _, _, _, mobile = _G.GetGuildRosterInfo(i)
                local normalized = ABLogic.NormalizeName(safeText(name))
                if normalized and online then guildSet[normalized] = true end
            end
            guild = guildSet
        end
    end

    self._trustedSets = { friends = friends, guild = guild }
    self._trustedSetsAt = now
    return self._trustedSets
end

function addon:IsTrusted(name)
    if type(self.db) ~= "table" then return true end
    if self.db.blockAll then return false end
    local sets = self:BuildTrustedSets()
    return ABLogic.IsTrusted(name, sets.friends, sets.guild,
        self.db.trustFriends ~= false, self.db.trustGuild ~= false, false)
end

local function hidePopup(popupID)
    if type(_G.StaticPopup_Hide) == "function" then
        local ok = pcall(_G.StaticPopup_Hide, popupID)
        return ok
    end
    return false
end

function addon:DeclinePendingFriendInvites()
    if not self:OptionOn("social", "blockFriendRequests") then return end
    local getNum, getInfo, decline = _G.BNGetNumFriendInvites, _G.BNGetFriendInviteInfo, _G.BNDeclineFriendInvite
    if type(getNum) ~= "function" or type(getInfo) ~= "function" or type(decline) ~= "function" then
        return
    end
    local num = safeCall(getNum)
    if type(num) ~= "number" then return end
    for i = num, 1, -1 do
        local id = safeCall(getInfo, i)
        if id ~= nil and not isSecret(id) then
            if pcall(decline, id) then self:Bump("friendRequests") end
        end
    end
end

function addon:RegisterBlockerEvents()
    local function active(sectionKey, optionKey)
        return self:OptionOn(sectionKey, optionKey)
    end

    local function blockDuel(name)
        if self:IsTrusted(name) then return end
        if type(_G.CancelDuel) == "function" then pcall(_G.CancelDuel) end
        hidePopup("DUEL_REQUESTED")
        hidePopup("DUEL_TO_THE_DEATH_REQUESTED")
        self:Bump("duels")
    end
    self:RegisterEvent("DUEL_REQUESTED", function(name)
        if active("duels", "blockDuels") then blockDuel(safeText(name)) end
    end, "ab_duel")
    self:RegisterEvent("DUEL_TO_THE_DEATH_REQUESTED", function(name)
        if active("duels", "blockDuels") then blockDuel(safeText(name)) end
    end, "ab_dueldeath")

    self:RegisterEvent("PARTY_INVITE_REQUEST", function(name, _, _, _, _, _, _, inviterGUID)
        if not active("groups", "blockPartyInvites") then return end
        local plainName = safeText(name)
        if plainName and not self:IsTrusted(plainName) then
            if type(_G.DeclineGroup) == "function" then pcall(_G.DeclineGroup) end
            hidePopup("PARTY_INVITE")
            hidePopup("PARTY_INVITE_XREALM")
            self:Bump("partyInvites")
        end
    end, "ab_partyinvite")

    self:RegisterEvent("TRADE_SHOW", function()
        if not active("social", "blockTradeRequests") then return end
        local target = safeText(safeCall(_G.UnitName, "npc"))
        if not self:IsTrusted(target) then
            if type(_G.CancelTrade) == "function" then pcall(_G.CancelTrade) end
            self:Bump("trades")
        end
    end, "ab_trade")

    self:RegisterEvent("QUEST_DETAIL", function()
        if not active("social", "blockSharedQuests") then return end
        local npcName = safeText(safeCall(_G.UnitName, "questnpc"))
        if not npcName then return end
        local isPlayer = safeCall(_G.UnitIsPlayer, npcName)
        local inGroup = safeCall(_G.UnitInParty, npcName) or safeCall(_G.UnitInRaid, npcName)
        if isPlayer and inGroup and not self:IsTrusted(npcName) then
            if type(_G.DeclineQuest) == "function" then pcall(_G.DeclineQuest) end
            self:Bump("sharedQuests")
        end
    end, "ab_sharedquest")

    self:RegisterEvent("BN_FRIEND_INVITE_ADDED", function()
        self:DeclinePendingFriendInvites()
    end, "ab_friendreq")

    self:RegisterEvent("READY_CHECK", function()
        if not active("popups", "declineReadyChecks") then return end
        local confirm = (_G.C_PartyInfo and _G.C_PartyInfo.ConfirmReadyCheck) or _G.ConfirmReadyCheck
        if type(confirm) == "function" then
            if pcall(confirm, false) then self:Bump("readyChecks") end
        end
    end, "ab_readycheck")

    self:RegisterEvent("CINEMATIC_START", function(canBeCancelled)
        if not active("movies", "skipCinematics") then return end
        if canBeCancelled == false then return end
        if type(_G.StopCinematic) == "function" then
            if pcall(_G.StopCinematic) then self:Bump("cinematics") end
        end
    end, "ab_cinematic")

    self:RegisterEvent("PLAY_MOVIE", function()
        if not active("movies", "skipMovies") then return end
        local frame = _G.MovieFrame
        if frame and type(frame.FinishMovie) == "function" then
            if pcall(function() frame:FinishMovie() end) then self:Bump("movies") end
        end
    end, "ab_movie")
end

--------------------------------------------------------------------------------
-- Chat filters (discard-only; payloads may be secret under lockdown)
--------------------------------------------------------------------------------

function addon:ChatFilterCallback(eventKey)
    return function(arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9, arg10, lineID)
        if type(self.db) ~= "table" or self.db.enabled == false then return end
        if isSecret(arg1) or isSecret(arg2) then return end

        if eventKey == "CHAT_MSG_MONSTER_EMOTE" then
            if self:OptionOn("alerts", "hideBossEmotes") then
                self:BumpOnce((not isSecret(lineID)) and lineID or nil, "bossEmotes")
                return true
            end
            return
        end
        if eventKey == "CHAT_MSG_RAID_WARNING" then
            if self:OptionOn("alerts", "hideRaidWarnings") then
                self:BumpOnce((not isSecret(lineID)) and lineID or nil, "raidWarnings")
                return true
            end
            return
        end
        if eventKey == "CHAT_MSG_SYSTEM" then
            if self:OptionOn("chat", "hideFriendSpam") and type(arg1) == "string" then
                local online = self._friendOnlinePattern
                local offline = self._friendOfflinePattern
                if (online and string.match(arg1, online)) or (offline and string.match(arg1, offline)) then
                    self:BumpOnce((not isSecret(lineID)) and lineID or nil, "friendSpam")
                    return true
                end
            end
            return
        end

        if self:OptionOn("chat", "dedupeRepeats") then
            local signature = ABLogic.Signature(eventKey, safeText(arg2), safeText(arg4), arg1)
            if signature then
                local now = (type(GetTime) == "function") and GetTime() or 0
                local discard, isNew = ABLogic.DedupeDecision(
                    self._dedupe, (not isSecret(lineID)) and lineID or nil, signature, now, 4, 1)
                if discard and isNew then self:Bump("chatDuplicates") end
                if discard then return true end
            end
        end
    end
end

function addon:RegisterChatFilters()
    local util = _G.ChatFrameUtil
    if not util or type(util.AddMessageEventFilter) ~= "function" then return end
    self._friendOnlinePattern = ABLogic.TemplatePattern(_G.ERR_FRIEND_ONLINE_SS)
    self._friendOfflinePattern = ABLogic.TemplatePattern(_G.ERR_FRIEND_OFFLINE_S)
    local events = {
        "CHAT_MSG_MONSTER_EMOTE", "CHAT_MSG_RAID_WARNING", "CHAT_MSG_SYSTEM",
    }
    for _, eventKey in ipairs(DEDUPE_EVENTS) do events[#events + 1] = eventKey end
    for _, eventKey in ipairs(events) do
        local ok = pcall(util.AddMessageEventFilter, eventKey, self:ChatFilterCallback(eventKey))
        if not ok then
            -- Older clients may lack an event name; never fail addon load.
        end
    end
end

--------------------------------------------------------------------------------
-- Native-backed settings (remember prior value, restore on disable)
--------------------------------------------------------------------------------

local function cvarBool(name)
    if _G.C_CVar and type(_G.C_CVar.GetCVarBool) == "function" then
        return _G.C_CVar.GetCVarBool(name)
    end
    if type(_G.GetCVarBool) == "function" then
        return _G.GetCVarBool(name)
    end
    return nil
end

local function cvarExists(name)
    if _G.C_CVar and type(_G.C_CVar.GetCVar) == "function" then
        return _G.C_CVar.GetCVar(name) ~= nil
    end
    return false
end

local function setCVarBool(name, value)
    local fn = (_G.C_CVar and _G.C_CVar.SetCVar) or _G.SetCVar
    if type(fn) ~= "function" then return false end
    return pcall(fn, name, value and 1 or 0)
end

-- kind: "bool" (function takes bool) or "cvarOn"/"cvarOff" (CVar target value).
local NATIVE_SPECS = {
    autoDeclineGuildInvites = {
        kind = "bool", priorKey = "_priorGuildAutoDecline", section = "groups",
        available = function() return type(_G.SetAutoDeclineGuildInvites) == "function" end,
        read = function() return _G.GetAutoDeclineGuildInvites and _G.GetAutoDeclineGuildInvites() or nil end,
        set = function(value) _G.SetAutoDeclineGuildInvites(value == true) end,
    },
    profanityFilter = {
        kind = "cvar", cvar = "profanityFilter", onValue = true, priorKey = "_priorProfanityFilter", section = "chat",
        available = function() return cvarExists("profanityFilter") end,
        read = function() return cvarBool("profanityFilter") end,
        set = function(value) setCVarBool("profanityFilter", value) end,
    },
    mutePetSounds = {
        kind = "cvar", cvar = "Sound_EnablePetSounds", onValue = false, priorKey = "_priorPetSounds", section = "sounds",
        available = function() return cvarExists("Sound_EnablePetSounds") end,
        read = function() return cvarBool("Sound_EnablePetSounds") end,
        set = function(value) setCVarBool("Sound_EnablePetSounds", value) end,
    },
    muteEmoteSounds = {
        kind = "cvar", cvar = "Sound_EnableEmoteSounds", onValue = false, priorKey = "_priorEmoteSounds", section = "sounds",
        available = function() return cvarExists("Sound_EnableEmoteSounds") end,
        read = function() return cvarBool("Sound_EnableEmoteSounds") end,
        set = function(value) setCVarBool("Sound_EnableEmoteSounds", value) end,
    },
    muteErrorSpeech = {
        kind = "cvar", cvar = "Sound_EnableErrorSpeech", onValue = false, priorKey = "_priorErrorSpeech", section = "sounds",
        available = function() return cvarExists("Sound_EnableErrorSpeech") end,
        read = function() return cvarBool("Sound_EnableErrorSpeech") end,
        set = function(value) setCVarBool("Sound_EnableErrorSpeech", value) end,
    },
    mutePingSounds = {
        kind = "cvar", cvar = "Sound_EnablePingSounds", onValue = false, priorKey = "_priorPingSounds", section = "sounds",
        available = function() return cvarExists("Sound_EnablePingSounds") end,
        read = function() return cvarBool("Sound_EnablePingSounds") end,
        set = function(value) setCVarBool("Sound_EnablePingSounds", value) end,
    },
}

function addon:NativeOptionAvailable(optionKey)
    local spec = NATIVE_SPECS[optionKey]
    if not spec then return true end
    local ok, result = pcall(spec.available)
    return ok and result == true
end

function addon:SyncNative(optionKey, desiredOn)
    local spec = NATIVE_SPECS[optionKey]
    if not spec then return end
    if not self._nativeApplied then self._nativeApplied = {} end
    if desiredOn then
        if not self._nativeApplied[optionKey] then
            if type(self.db) == "table" and self.db[spec.priorKey] == nil then
                local prior = spec.read()
                if type(prior) == "boolean" then self.db[spec.priorKey] = prior end
            end
            pcall(spec.set, spec.onValue)
            self._nativeApplied[optionKey] = true
        end
    else
        if self._nativeApplied[optionKey] then
            local prior = type(self.db) == "table" and self.db[spec.priorKey] or nil
            if type(prior) == "boolean" then
                pcall(spec.set, prior)
            elseif spec.kind == "bool" then
                pcall(spec.set, false)
            else
                pcall(spec.set, not spec.onValue)
            end
            self._nativeApplied[optionKey] = false
            if type(self.db) == "table" then self.db[spec.priorKey] = nil end
        end
    end
end

function addon:SyncAllNative()
    for optionKey, spec in pairs(NATIVE_SPECS) do
        self:SyncNative(optionKey, self:OptionOn(spec.section, optionKey))
    end
end

--------------------------------------------------------------------------------
-- Options panel (shared RGX controls, BLU-family layout)
--------------------------------------------------------------------------------

function addon:ToggleSection(sectionKey)
    local section = ABLogic.SECTION_BY_KEY[sectionKey]
    if not section then return end
    local turningOn = self.db[section.master] ~= true
    self.db[section.master] = turningOn
    if turningOn and section.primary and self.db[section.primary] ~= true then
        self.db[section.primary] = true
    end
    self:SyncAllNative()
    if self.panel then
        self.panel:InvalidateAllTabs()
        self.panel:Refresh()
        if not turningOn and self._currentTab == self:TabIndexForSection(sectionKey) then
            self:GoGeneral()
        end
    end
end

function addon:TabIndexForSection(sectionKey)
    for index, section in ipairs(ABLogic.SECTIONS) do
        if section.key == sectionKey then return index + 1 end
    end
    return 1
end

function addon:GoGeneral()
    self._currentTab = 1
    if self.panel and self.panel.SelectTab then
        self.panel:SelectTab(1)
    end
end

function addon:StatsText()
    local stats = type(self.db) == "table" and self.db.stats or {}
    local function n(key) return tostring(tonumber(stats[key]) or 0) end
    return table.concat({
        "Blocked so far: duels " .. n("duels") .. ", party invites " .. n("partyInvites")
            .. ", friend requests " .. n("friendRequests"),
        "Trades " .. n("trades") .. ", shared quests " .. n("sharedQuests")
            .. ", ready checks " .. n("readyChecks"),
        "Repeated chat lines " .. n("chatDuplicates") .. ", friend spam " .. n("friendSpam"),
        "Boss emotes " .. n("bossEmotes") .. ", raid-warning lines " .. n("raidWarnings")
            .. ", cinematics " .. n("cinematics") .. ", movies " .. n("movies"),
    }, "\n")
end

function addon:BuildGeneralTab(frame)
    local UI = assert(_G.RGXFramework:GetUI())
    local canvas = frame._rgxCanvas or frame
    local columns = { UI:CreateColumns(canvas, 2, { gap = 14 }) }
    local flows = {}
    for index, column in ipairs(columns) do
        flows[index] = UI:CreateFlowLayout(column, { gap = 10 })
    end
    local function addCard(column, title)
        local card = UI:CreateCard(columns[column], { title = title })
        flows[column]:Add(card, { fill = true })
        return card
    end

    local general = addCard(1, "General")
    local master = UI:CreateSwitch(general.content, {
        key = "enabled", label = "Enable Annoyance Blocker", storage = self.db, default = true,
        onChange = function()
            self:SyncAllNative()
            if self.panel then self.panel:InvalidateAllTabs(); self.panel:Refresh() end
        end,
    })
    general.flow:Add(master, { fill = true })
    local note = UI:CreateLabel(general.content, {
        text = "Every blocker is off until you enable its section. AB only ever declines or hides — it never accepts anything for you.",
        size = "small", color = "muted", wrap = true,
    })
    general.flow:Add(note, { fill = true })

    local stats = addCard(1, "Activity")
    local statsLabel = UI:CreateLabel(stats.content, {
        text = self:StatsText(), size = "small", color = "muted", wrap = true,
    })
    stats.flow:Add(statsLabel, { fill = true })

    local gridCard = addCard(2, "Categories")
    local hint = UI:CreateLabel(gridCard.content, {
        text = "Click a category to open it. Right-click to enable or disable the whole section.",
        size = "small", color = "muted", wrap = true,
    })
    gridCard.flow:Add(hint, { fill = true })

    local grid = CreateFrame("Frame", nil, gridCard.content)
    local columnsPerRow, buttonHeight, gap = 4, 55, 6
    local gridFlow = UI:CreateFlowLayout(grid, { gap = gap })
    gridCard.flow:Add(grid, { fill = true })
    local row = {}
    for index, section in ipairs(ABLogic.SECTIONS) do
        local button = CreateFrame("Button", nil, grid, "BackdropTemplate")
        button:SetHeight(buttonHeight)
        row[#row + 1] = { child = button, fill = true }
        if index % columnsPerRow == 0 or index == #ABLogic.SECTIONS then
            gridFlow:AddRow(row, { height = buttonHeight })
            row = {}
        end
        button:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8x8",
            edgeFile = "Interface\\Buttons\\WHITE8x8",
            edgeSize = 1,
        })
        local icon = button:CreateTexture(nil, "ARTWORK")
        icon:SetSize(16, 16)
        icon:SetPoint("TOP", 0, -5)
        icon:SetTexture(section.icon)
        local title = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        title:SetPoint("TOPLEFT", button, "TOPLEFT", 3, -24)
        title:SetPoint("TOPRIGHT", button, "TOPRIGHT", -3, -24)
        title:SetJustifyH("CENTER")
        title:SetText(section.title)
        local state = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        state:SetPoint("BOTTOM", 0, 5)
        local sectionOn = self.db[section.master] == true and self.db.enabled ~= false
        state:SetText(sectionOn and "ON" or "OFF")
        if sectionOn then
            state:SetTextColor(0.35, 0.9, 0.5)
            button:SetBackdropBorderColor(0.35, 0.65, 0.4, 1)
        else
            state:SetTextColor(0.55, 0.55, 0.55)
            button:SetBackdropBorderColor(0.22, 0.25, 0.28, 1)
        end
        button:SetBackdropColor(0.05, 0.06, 0.07, 0.92)
        button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        button:SetScript("OnClick", function(_, mouseButton)
            if mouseButton == "RightButton" then
                self:ToggleSection(section.key)
            else
                local tabIndex = self:TabIndexForSection(section.key)
                self._currentTab = tabIndex
                if self.panel and self.panel.SelectTab then self.panel:SelectTab(tabIndex) end
            end
        end)
        button:SetScript("OnEnter", function()
            button:SetBackdropBorderColor(0.05, 0.85, 1, 1)
        end)
        button:SetScript("OnLeave", function()
            local on = self.db[section.master] == true and self.db.enabled ~= false
            button:SetBackdropBorderColor(on and 0.35 or 0.22, on and 0.65 or 0.25, on and 0.4 or 0.28, 1)
        end)
    end

    grid:SetHeight(gridFlow:Apply())
    grid:HookScript("OnSizeChanged", function() gridFlow:Apply() end)

    for _, card in ipairs({ general, stats, gridCard }) do card:AutoHeight() end
    local used = 0
    for _, flow in ipairs(flows) do used = math.max(used, flow:Apply()) end
    gridFlow:Apply()
    frame:SetContentHeight(math.max(330, used + 8))
end

function addon:BuildSectionTab(frame, section)
    local UI = assert(_G.RGXFramework:GetUI())
    local canvas = frame._rgxCanvas or frame
    local columns = { UI:CreateColumns(canvas, 2, { gap = 14 }) }
    local flows = {}
    for index, column in ipairs(columns) do
        flows[index] = UI:CreateFlowLayout(column, { gap = 10 })
    end
    local function addCard(column, title)
        local card = UI:CreateCard(columns[column], { title = title })
        flows[column]:Add(card, { fill = true })
        return card
    end

    local main = addCard(1, section.title)
    local master = UI:CreateSwitch(main.content, {
        key = section.master, label = "Enable " .. section.title .. " section", storage = self.db, default = false,
        onChange = function()
            if self.db[section.master] == true and section.primary and self.db[section.primary] ~= true then
                self.db[section.primary] = true
            end
            self:SyncAllNative()
            if self.panel then
                self.panel:InvalidateAllTabs()
                self.panel:Refresh()
                if self.db[section.master] ~= true then self:GoGeneral() end
            end
        end,
    })
    main.flow:Add(master, { fill = true })
    if section.blurb then
        local blurb = UI:CreateLabel(main.content, {
            text = section.blurb, size = "small", color = "muted", wrap = true,
        })
        main.flow:Add(blurb, { fill = true })
    end
    for _, option in ipairs(section.options) do
        if self:NativeOptionAvailable(option.key) then
            local widget = UI:CreateSwitch(main.content, {
                key = option.key, label = option.label, storage = self.db, default = false,
                onChange = function()
                    self:SyncNative(option.key, self:OptionOn(section.key, option.key))
                    if self.panel then self.panel:InvalidateAllTabs(); self.panel:Refresh() end
                end,
            })
            main.flow:Add(widget, { fill = true })
            local desc = UI:CreateLabel(main.content, {
                text = option.desc, size = "small", color = "muted", wrap = true,
            })
            main.flow:Add(desc, { fill = true })
        end
    end

    local side = addCard(2, section.title == "Social" and "Trusted players" or "How this works")
    if section.key == "social" then
        local function exceptionToggle(key, label)
            local widget = UI:CreateSwitch(side.content, {
                key = key, label = label, storage = self.db, default = key ~= "blockAll",
                onChange = function()
                    if self.panel then self.panel:InvalidateAllTabs(); self.panel:Refresh() end
                end,
            })
            side.flow:Add(widget, { fill = true })
            return widget
        end
        exceptionToggle("trustFriends", "Never block friends")
        exceptionToggle("trustGuild", "Never block guild members")
        exceptionToggle("blockAll", "Block everyone (ignore exceptions)")
        local note = UI:CreateLabel(side.content, {
            text = "Exceptions also apply to Duels and Groups. When a player's identity cannot be checked, AB lets the request through unless Block everyone is on.",
            size = "small", color = "muted", wrap = true,
        })
        side.flow:Add(note, { fill = true })
    else
        local noteText = "Every option here is off until you enable it. Turning the section off restores any native settings AB changed."
        if section.key == "duels" or section.key == "groups" then
            noteText = "Friends and guild members are exempt by default. Configure exceptions on the Social page."
        end
        local note = UI:CreateLabel(side.content, {
            text = noteText,
            size = "small", color = "muted", wrap = true,
        })
        side.flow:Add(note, { fill = true })
    end

    main:AutoHeight()
    side:AutoHeight()
    for _, flow in ipairs(flows) do flow:Apply() end
    frame:SetContentHeight(330)
end

function addon:DiagnosticsText()
    local version = safeCall(C_AddOns and C_AddOns.GetAddOnMetadata, "AB", "Version")
        or safeCall(_G.GetAddOnMetadata, "AB", "Version") or "unknown"
    local build = type(GetBuildInfo) == "function" and select(4, GetBuildInfo()) or "unknown"
    local lines = {
        "Addon: " .. tostring(version),
        "Framework: " .. tostring(_G.RGXFramework and _G.RGXFramework.version or "unknown"),
        "Client build: " .. tostring(build),
        "Global: " .. (self.db.enabled ~= false and "enabled" or "paused"),
        "",
    }
    for _, section in ipairs(ABLogic.SECTIONS) do
        local state = self.db[section.master] == true and "ON" or "off"
        local active = {}
        for _, option in ipairs(section.options) do
            if self.db[option.key] == true then active[#active + 1] = option.key end
        end
        lines[#lines + 1] = section.title .. ": " .. state
            .. (#active > 0 and (" (" .. table.concat(active, ", ") .. ")") or "")
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = self:StatsText()
    return table.concat(lines, "\n")
end

function addon:SetDebugActive(active)
    if not self._debugWrench or not self._debugWrench.gear then return end
    -- Keep the wrench legible on the dark header: full-colour grey when idle,
    -- brand cyan while the Debug page is open.
    self._debugWrench.gear:SetDesaturated(active and false or true)
    if active then
        self._debugWrench.gear:SetVertexColor(0.2, 0.85, 1)
    else
        self._debugWrench.gear:SetVertexColor(0.82, 0.82, 0.82)
    end
end

function addon:BuildDebugTab(frame)
    local UI = assert(_G.RGXFramework:GetUI())
    local canvas = frame._rgxCanvas or frame
    local card = UI:CreateCard(canvas, { title = "AB diagnostics" })
    card:SetPoint("TOPLEFT", canvas, "TOPLEFT", 0, 0)
    card:SetPoint("TOPRIGHT", canvas, "TOPRIGHT", 0, 0)
    local text = UI:CreateLabel(card.content, {
        text = self:DiagnosticsText(), size = "small", color = "muted", wrap = true,
    })
    card.flow:Add(text, { fill = true })
    local copy = UI:CreateButton(card.content, {
        text = "Copy diagnostics", width = 140, height = 22,
        onClick = function()
            _G.RGXFramework:ShowExportDialog("Annoyance Blocker diagnostics", self:DiagnosticsText())
        end,
    })
    card.flow:Add(copy)
    card:AutoHeight()
    frame:SetContentHeight(math.max(330, card:GetHeight() + 10))
    frame:HookScript("OnShow", function() self:SetDebugActive(true) end)
    frame:HookScript("OnHide", function() self:SetDebugActive(false) end)
end

function addon:BuildOptionsPanel()
    local UI = assert(_G.RGXFramework:GetUI())
    self._currentTab = 1
    local tabs = {
        { text = "General", icon = "Interface\\Icons\\INV_Misc_Gear_08",
          content = function(frame) self:BuildGeneralTab(frame) end },
    }
    for _, section in ipairs(ABLogic.SECTIONS) do
        local captured = section
        tabs[#tabs + 1] = {
            text = captured.title, icon = captured.icon,
            content = function(frame) self:BuildSectionTab(frame, captured) end,
        }
    end
    tabs[#tabs + 1] = {
        text = "Profiles", icon = "Interface\\Icons\\Ability_Marksmanship",
        content = function(frame)
            UI:CreateProfilesPanel(frame._rgxCanvas or frame, {
                db = self.db,
                title = "Profiles",
                description = "Create, switch, and manage saved blocker profiles.",
                onChange = function() self:SyncAllNative() end,
            })
            frame:SetContentHeight(330)
        end,
    }
    tabs[#tabs + 1] = {
        text = "Debug", icon = "Interface\\Icons\\INV_Misc_Wrench_01",
        content = function(frame) self:BuildDebugTab(frame) end,
    }

    local function openDebug()
        self._currentTab = #tabs
        self.panel:SelectTab(#tabs)
    end
    local debugIcon = "Interface\\Icons\\INV_Misc_Wrench_01"
    local Design = _G.RGXDesign
    local brandObj
    if Design and type(Design.RegisterBrand) == "function" then
        local ok, value = pcall(function()
            return Design:RegisterBrand("AB", {
                primary = { 0.545, 0.082, 0.220 },
                accent  = { 0.741, 0.765, 0.780 },
            }, nil)
        end)
        if ok then brandObj = value end
    end
    local brandTheme = { primary = { 0.545, 0.082, 0.220 }, accent = { 0.741, 0.765, 0.780 } }
    local function banner(frame)
        UI:CreateLabel(frame, {
            text = "Block unwanted requests, chat spam, popups, cinematics and noise — all independently configurable.",
            width = 720, color = "normal",
        }):SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -22)
        UI:CreateLabel(frame, {
            text = "Less noise. More gameplay.",
            width = 720, color = "muted",
        }):SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -44)
    end
    self.panel = UI:CreateOptionsPanel({
        addonName = "AB",
        addonBrand = brandObj,
        title = "|cff8B1538RGX|r |cffffffff|| Annoyance Blocker|r",
        sidebarTitle = "Annoyance Blocker",
        icon = "Interface\\AddOns\\RGX-Framework\\media\\square.tga",
        subtitle = "Less noise. More gameplay.",
        author = "DonnieDice",
        width = 840,
        height = 690,
        maxPerRow = 6,
        openInSettings = true,
        registerInSettings = true,
        closeButton = false,
        bannerHeight = 74,
        banner = banner,
        headerAction = {
            icon = debugIcon, tooltip = "Open AB diagnostics", onClick = openDebug,
        },
        theme = brandTheme,
        tabs = tabs,
    })

    self._debugWrench = self.panel.headerActionButton
    if not self._debugWrench and self.panel._versionText then
        self._debugWrench = UI:CreateConfigButton(self.panel._versionText, {
            width = 18, height = 18, x = 6,
            tooltip = "Open AB diagnostics",
            onClick = openDebug,
        })
        self._debugWrench.gear:SetTexture(debugIcon)
        self._debugWrench.gear:SetTexCoord(0, 1, 0, 1)
    end
    self:SetDebugActive(false)

    -- The wrench reflects whichever page is selected, including selections the
    -- framework makes itself (panel open, tab click, wrench click).
    if type(self.panel.SelectTab) == "function" then
        local baseSelectTab = self.panel.SelectTab
        self.panel.SelectTab = function(panel, index)
            baseSelectTab(panel, index)
            self:SetDebugActive(index == #tabs)
        end
    end
end

--------------------------------------------------------------------------------
-- Slash commands: /rgxab (and /ab where Blizzard has not claimed it)
--------------------------------------------------------------------------------

function addon:RegisterAltSlash()
    local locale = type(GetLocale) == "function" and GetLocale() or ""
    if locale == "esES" or locale == "esMX" then return end
    if rawget(_G, "SLASH_AB1") ~= nil then return end
    if type(RGX.RegisterSlashCommand) ~= "function" then return end
    RGX:RegisterSlashCommand("ab", function(msg) self:HandleSlash(msg) end, "RGXAB_ALT")
end

function addon:PrintHelp()
    self:Print("RGX | Annoyance Blocker")
    self:Print("  /rgxab            - open options")
    self:Print("  /rgxab pause      - pause all blockers (native settings restored)")
    self:Print("  /rgxab resume     - resume blockers")
    self:Print("  /rgxab status     - show section states")
    self:Print("  /ab works too, except in esES/esMX where Blizzard owns /ab (raid warning)")
end

function addon:HandleSlash(msg)
    local text = string.lower(trim(tostring(msg or "")))
    if text == "" then
        if self.panel and self.panel.Open then
            local ok = pcall(function() self.panel:Open() end)
            if not ok then self:PrintHelp() end
        else
            self:PrintHelp()
        end
        return
    end
    if text == "help" then
        self:PrintHelp()
    elseif text == "pause" then
        self.db.enabled = false
        self:SyncAllNative()
        if self.panel then self.panel:InvalidateAllTabs(); self.panel:Refresh() end
        self:Print("paused — all blockers off, native settings restored")
    elseif text == "resume" then
        self.db.enabled = true
        self:SyncAllNative()
        if self.panel then self.panel:InvalidateAllTabs(); self.panel:Refresh() end
        self:Print("resumed")
    elseif text == "status" then
        self:Print("global: " .. (self.db.enabled ~= false and "enabled" or "paused"))
        for _, section in ipairs(ABLogic.SECTIONS) do
            self:Print("  " .. section.title .. ": " .. (self.db[section.master] == true and "ON" or "off"))
        end
    else
        self:Print("unknown command '" .. text .. "' - /rgxab help")
    end
end
