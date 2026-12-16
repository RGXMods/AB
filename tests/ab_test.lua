-- Offline tests for AB pure logic.
-- Run: lua5.1 tests/ab_test.lua   (from the addon root)
-- Stubs the RGX-Framework entry points, loads AB.lua, and exercises the pure
-- ABLogic module plus native-setting sync. No game client.

local failures, passes = 0, 0
local function check(name, cond)
    if cond then
        passes = passes + 1
        print("PASS " .. name)
    else
        failures = failures + 1
        print("FAIL " .. name)
    end
end

-- --- Stubs -------------------------------------------------------------------
local capturedOpts = nil
local stubAddon = { db = {}, _prints = {} }
function stubAddon:Print(msg) self._prints[#self._prints + 1] = tostring(msg) end
function stubAddon:Warn(msg) self:Print(msg) end
function stubAddon:Error(msg) self:Print(msg) end
function stubAddon:RegisterEvent() end

local requestedMinimum
_G.RGXFramework = {
    RequireContract = function(_, _, _, minimum)
        requestedMinimum = minimum
        return true
    end,
}
_G.RGXAddon = function(name, opts)
    if type(opts) == "table" then
        capturedOpts = opts
        return stubAddon
    end
    return function(o)
        capturedOpts = o
        return stubAddon
    end
end
UIParent = {}
GetTime = function() return 1000 end

local namespace = {}
local chunk, err = loadfile("AB.lua")
if not chunk then
    print("FAIL load addon: " .. tostring(err))
    os.exit(1)
end
chunk("AB", namespace)

local toc = assert(io.open("AB.toc", "r"))
local tocText = toc:read("*a")
local tocMinimum = tocText:match("## X%-RGX%-Framework%-MinVersion:%s*(%d+%.%d+%.%d+)")
local tocTitle = tocText:match("## Title:%s*([^\r\n]+)")
toc:close()
check("Debug page Framework minimum is enforced at load and agrees with the TOC",
    requestedMinimum == "2.28.6" and requestedMinimum == tocMinimum)

-- Settings category label: the framework falls back to the panel title when a
-- panel does not override sidebarTitle, so AB must keep the family title here
-- to read "RGX | Annoyance Blocker" in the Settings addon list.
local abSource = assert(io.open("AB.lua", "r")):read("*a")
local familyTitle = "|cff8B1538RGX|r |cffffffff|| Annoyance Blocker|r"
check("options panel does not override the family Settings category title",
    abSource:find("sidebarTitle%s*=") == nil)
check("options panel keeps the family title string",
    abSource:find(familyTitle, 1, true) ~= nil)
check("TOC addon-list title matches the panel family title",
    tocTitle == familyTitle)

check("contract opts captured", type(capturedOpts) == "table" and capturedOpts.brand == "8B1538")
check("minimap disabled and rgxab slash registered",
    capturedOpts.minimap == false and capturedOpts.slash[1] == "rgxab")
local defaults = capturedOpts.db
check("safe defaults: global on, every section and blocker off",
    defaults.enabled == true and defaults.blockAll == false)
local ABLogic = stubAddon.ABLogic

-- --- Options navigation (BLU-family layout) ----------------------------------
local NAV_ROWS, NAV_COLS = 2, 4
local seen = {}
local keys = 0
for _, entry in ipairs(ABLogic.NAV or {}) do
    keys = keys + 1
    check("NAV entry " .. tostring(entry.key) .. " is unique", seen[entry.key] == nil)
    seen[entry.key] = true
    check("NAV entry " .. tostring(entry.key) .. " is inside the 2x4 grid",
        entry.row >= 1 and entry.row <= NAV_ROWS and entry.col >= 1 and entry.col <= NAV_COLS)
end
check("NAV covers every section exactly once", keys == #ABLogic.SECTIONS)
for _, section in ipairs(ABLogic.SECTIONS) do
    check("NAV contains section " .. section.key, seen[section.key] == true)
end
check("NAV has no Debug entry", seen.debug == nil and seen.profiles == nil and seen.general == nil)

for _, width in ipairs({ 600, 682, 840 }) do
    local layout = ABLogic.ComputeNavLayout(width)
    check("layout " .. width .. ": 8 tiles", #layout.tiles == 8)
    check("layout " .. width .. ": two rows by four columns",
        layout.rows == 2 and layout.tiles[8].row == 2 and layout.tiles[8].col == 4)
    local first = layout.tiles[1]
    for _, tile in ipairs(layout.tiles) do
        check("layout " .. width .. ": equal tile widths", math.abs(tile.width - first.width) < 1e-6)
        check("layout " .. width .. ": tile height 31", math.abs(tile.height - 31) < 1e-6)
    end
    check("layout " .. width .. ": horizontal gap 5",
        math.abs(layout.tiles[2].x - (first.x + first.width + 5)) < 1e-6)
    check("layout " .. width .. ": vertical gap 5",
        math.abs(layout.tiles[5].y - (first.y - 31 - 5)) < 1e-6)
    local last = layout.tiles[4]
    check("layout " .. width .. ": last right edge at width - 17",
        math.abs((last.x + last.width) - (width - 17)) < 1e-6)
    check("layout " .. width .. ": tiles start 9 units after the divider",
        math.abs(first.x - (layout.dividerX + 9)) < 1e-6)
    check("layout " .. width .. ": management x is 11", math.abs(layout.management[1].x - 11) < 1e-6)
    check("layout " .. width .. ": management heights equal",
        math.abs(layout.management[1].height - layout.management[2].height) < 1e-6)
    check("layout " .. width .. ": management gap 2",
        math.abs((layout.management[1].y - layout.management[1].height) - layout.management[2].y - 2) < 1e-6)
    check("layout " .. width .. ": management shares the top tile-row edge",
        math.abs(layout.management[1].y - first.y) < 1e-6)
    check("layout " .. width .. ": management shares the bottom tile-row edge",
        math.abs((layout.management[2].y - layout.management[2].height) - (layout.tiles[5].y - 31)) < 1e-6)
    check("layout " .. width .. ": nav height is block + 2 * 10", math.abs(layout.height - (67 + 20)) < 1e-6)
end

-- --- Navigation colors follow the resolved addon/global brand -----------------
local resolvedPrimary = { 0.000, 0.902, 1.000 }
stubAddon._brand = { Color = function(_, key)
    if key == "primary" then return resolvedPrimary[1], resolvedPrimary[2], resolvedPrimary[3] end
    return 1, 1, 1
end }
local function paintedNavButton()
    local button = { navId = "general", label = {}, icon = {} }
    function button:SetBackdropColor(...) self.fill = { ... } end
    function button:SetBackdropBorderColor(...) self.border = { ... } end
    function button.label:SetTextColor(...) self.color = { ... } end
    function button.icon:SetDesaturated(value) self.desaturated = value end
    stubAddon._currentPageId = "general"
    stubAddon:PaintNavButton(button)
    return button
end
local cyanNav = paintedNavButton()
check("global cyan paints the active navigation border",
    cyanNav.border[1] == 0 and cyanNav.border[2] == 0.902 and cyanNav.border[3] == 1)
check("bright global primary remains the active text color",
    cyanNav.label.color[1] == 0 and cyanNav.label.color[2] == 0.902 and cyanNav.label.color[3] == 1)
resolvedPrimary = { 0.545, 0.082, 0.220 }
local redNav = paintedNavButton()
check("per-addon mode keeps the exact RGX red navigation border",
    redNav.border[1] == 0.545 and redNav.border[2] == 0.082 and redNav.border[3] == 0.220)
check("dark red is lifted only for readable active text",
    redNav.label.color[1] > 0.545 and redNav.label.color[2] > 0.082 and redNav.label.color[3] > 0.220)
resolvedPrimary = { 1.000, 0.843, 0.000 }
stubAddon:PaintNavButton(redNav)
check("repainting an existing tile follows a live theme change",
    redNav.border[1] == 1 and redNav.border[2] == 0.843 and redNav.border[3] == 0)
stubAddon._brand = nil
resolvedPrimary = { 0.545, 0.082, 0.220 }
local fallbackNav = paintedNavButton()
check("missing brand object retains the RGX red fallback",
    fallbackNav.border[1] == 0.545 and fallbackNav.border[2] == 0.082 and fallbackNav.border[3] == 0.220)
local themeListener
local originalUpdateNav = stubAddon.UpdateNavHighlight
local themeRepaints = 0
stubAddon.UpdateNavHighlight = function() themeRepaints = themeRepaints + 1 end
stubAddon:SetPanelBrand({ OnChange = function(_, listener) themeListener = listener end })
check("panel brand change registers a navigation listener", type(themeListener) == "function")
themeListener()
check("live brand change repaints custom navigation immediately", themeRepaints == 1)
stubAddon.UpdateNavHighlight = originalUpdateNav
stubAddon._brand = nil

check("ABLogic module attached", type(ABLogic) == "table" and type(ABLogic.IsTrusted) == "function")

-- --- Section registry vs defaults --------------------------------------------
local expectedOrder = { "duels", "groups", "social", "chat", "popups", "alerts", "movies", "sounds" }
check("eight sections in fixed order", #ABLogic.SECTIONS == 8)
local orderOk = true
for i, key in ipairs(expectedOrder) do
    if ABLogic.SECTIONS[i].key ~= key then orderOk = false end
end
check("section order duels/groups/social/chat/popups/alerts/movies/sounds", orderOk)
local registryOk = true
for _, section in ipairs(ABLogic.SECTIONS) do
    if defaults[section.master] ~= false then registryOk = false end
    local primaryFound = false
    for _, option in ipairs(section.options) do
        if defaults[option.key] ~= false then registryOk = false end
        if option.key == section.primary then primaryFound = true end
    end
    if not primaryFound then registryOk = false end
    if type(section.icon) ~= "string" or section.icon == "" then registryOk = false end
end
check("every master/option defaults OFF and primary is a real option", registryOk)
check("trusted exceptions default friends+guild on, block-all off",
    defaults.trustFriends == true and defaults.trustGuild == true and defaults.blockAll == false)

-- --- Name normalization -------------------------------------------------------
check("realm stripped and lowercased", ABLogic.NormalizeName("DonnieDice-Some Realm") == "donniedice")
check("plain name normalized", ABLogic.NormalizeName("  Thrall ") == "thrall")
check("nil/empty names nil", ABLogic.NormalizeName(nil) == nil and ABLogic.NormalizeName("") == nil
    and ABLogic.NormalizeName("   ") == nil)

-- --- Trusted-player matrix -----------------------------------------------------
local friends = { thrall = true }
local guild = { jaina = true }
local function trusted(name, f, g, tf, tg, ba)
    return ABLogic.IsTrusted(name, f, g, tf, tg, ba)
end
check("friend is trusted", trusted("Thrall", friends, guild, true, true, false) == true)
check("guild member is trusted", trusted("Jaina-Realm", friends, guild, true, true, false) == true)
check("stranger is not trusted", trusted("Garrosh", friends, guild, true, true, false) == false)
check("block-all overrides trust", trusted("Thrall", friends, guild, true, true, true) == false)
check("no exception types -> nobody trusted", trusted("Thrall", friends, guild, false, false, false) == false)
check("unavailable friend identity fails open", trusted("Anyone", nil, guild, true, false, false) == true)
check("unavailable guild identity fails open", trusted("Anyone", friends, nil, false, true, false) == true)
check("unavailable identity still blocked by block-all", trusted("Anyone", nil, nil, true, true, true) == false)
check("unknown name fails open", trusted(nil, friends, guild, true, true, false) == true)
check("friend set used when guild trust off", trusted("Jaina", friends, guild, true, false, false) == false)

-- --- Localized templates -------------------------------------------------------
check("simple %s template matches",
    ABLogic.MatchesTemplate("Thrall has come online.", "%s has come online.") == true)
check("simple %s template rejects other text",
    ABLogic.MatchesTemplate("Thrall has gone offline.", "%s has come online.") == false)
check("positional %2$s/%1$s template matches any order",
    ABLogic.MatchesTemplate("Bob has invited Alice", "%2$s has invited %1$s") == true)
check("literal %% survives templating",
    ABLogic.MatchesTemplate("Score: 5 (100%)", "Score: %s (100%%)") == true)
check("magic characters are escaped",
    ABLogic.MatchesTemplate("a+b=c now", "a+b=c %s") == true
    and ABLogic.MatchesTemplate("aaab=c now", "a+b=c %s") == false
    and ABLogic.MatchesTemplate("axbyc now", "a.b.c %s") == false)
check("template without placeholder is inactive", ABLogic.TemplatePattern("no placeholders") == nil)
check("nil template never matches", ABLogic.MatchesTemplate("text", nil) == false)

-- --- Dedupe signatures -----------------------------------------------------------
local sig = ABLogic.Signature("CHAT_MSG_SAY", "Thrall-Realm", "General", "  Hello   World ")
local sig2 = ABLogic.Signature("CHAT_MSG_SAY", "thrall", "general", "hello world")
check("signature normalizes sender/channel/text", sig ~= nil and sig == sig2)
check("signature differs by channel",
    ABLogic.Signature("CHAT_MSG_SAY", "Thrall", "Trade", "hello world") ~= sig)
check("signature nil for incomplete payload",
    ABLogic.Signature("CHAT_MSG_SAY", nil, "General", "hi") == nil
    and ABLogic.Signature("CHAT_MSG_SAY", "Thrall", "General", "") == nil)

-- --- Dedupe decisions --------------------------------------------------------------
local state = ABLogic.NewDedupeState()
local discard, isNew = ABLogic.DedupeDecision(state, 101, sig, 1000, 4, 1)
check("first line allowed and new", discard == false and isNew == true)
discard, isNew = ABLogic.DedupeDecision(state, 101, sig, 1000.2, 4, 1)
check("same lineID replays decision, not new", discard == false and isNew == false)
discard, isNew = ABLogic.DedupeDecision(state, 102, sig, 1001, 4, 1)
check("identical new line inside window discarded", discard == true and isNew == true)
discard, isNew = ABLogic.DedupeDecision(state, 103, sig, 1010, 4, 1)
check("identical line after window allowed again", discard == false and isNew == true)
discard = ABLogic.DedupeDecision(state, 104, sig2 .. "x", 1010, 4, 1)
check("different signature allowed", discard == false)
local state2 = ABLogic.NewDedupeState()
ABLogic.DedupeDecision(state2, 201, sig, 0, 4, 2)
check("allowedRepeats=2 lets the second identical line through",
    ABLogic.DedupeDecision(state2, 202, sig, 1, 4, 2) == false)
check("allowedRepeats=2 discards the third",
    ABLogic.DedupeDecision(state2, 203, sig, 2, 4, 2) == true)

-- --- Section/option resolution ---------------------------------------------------

-- --- Panel opts contract (UI stub) -------------------------------------------
-- The nav block replaces the framework strip, so the panel must ask for
-- hideTabRow = true and expose exactly one header action (the debug button).
local capturedPanelOpts
local function anyFrame()
    local t = {}
    return setmetatable(t, { __index = function(self, key)
        local value = function() return anyFrame() end
        rawset(self, key, value)
        return value
    end })
end
local fakeUI = {}
function fakeUI:CreateOptionsPanel(opts)
    capturedPanelOpts = opts
    local panel = anyFrame()
    panel.InvalidateAllTabs = function() end
    panel.Refresh = function() end
    panel.SelectTab = function() end
    panel.bannerFrame = false -- the banner callback is not exercised here
    return panel
end
local oldGetUI = _G.RGXFramework.GetUI
_G.RGXFramework.GetUI = function() return fakeUI end
_G.RGXDesign = nil
local okBuild, buildErr = pcall(function() stubAddon:BuildOptionsPanel() end)
check("options panel builds against the UI stub" .. (okBuild and "" or (": " .. tostring(buildErr))), okBuild)
if capturedPanelOpts then
    check("panel asks the framework to hide its tab strip", capturedPanelOpts.hideTabRow == true)
    check("panel passes exactly one explicit header action", type(capturedPanelOpts.headerAction) == "table")
    check("header action is wired to the Debug page",
        type(capturedPanelOpts.headerAction) == "table"
            and type(capturedPanelOpts.headerAction.onClick) == "function"
            and capturedPanelOpts.headerAction.tooltip == "Open AB diagnostics")
    local debugTabs = 0
    for _, tab in ipairs(capturedPanelOpts.tabs or {}) do
        if tab.text == "Debug" then debugTabs = debugTabs + 1 end
    end
    check("Debug stays a page without a second navigation entry", debugTabs == 1)
    check("no navigation tile is labelled Debug", seen.debug == nil)
end
local oldFrame, oldSpecial = CreateFrame, UISpecialFrames
local function widget()
    local f = anyFrame()
    f.GetWidth = function() return 682 end
    f.GetHeight = function() return 87 end
    f.GetFrameLevel = function() return 2 end
    f.CreateTexture = widget
    f.CreateFontString = widget
    f.SetScript = function(self, key, fn) self[key] = fn end
    f.HookScript = f.SetScript
    f.SetDesaturated = function(self, value) self.dim = value end
    return f
end
CreateFrame, UISpecialFrames = widget, {}
local banner = widget()
local function levelFrame()
    local f = widget()
    f.strata, f.level = "MEDIUM", 4
    f.SetFrameStrata = function(self, value) self.strata = value end
    f.SetFrameLevel = function(self, value) self.level = value end
    f.GetFrameStrata = function() return "MEDIUM" end
    f.GetFrameLevel = function() return 4 end
    return f
end

local makePanel = fakeUI.CreateOptionsPanel
function fakeUI:CreateOptionsPanel(opts)
    local panel = makePanel(self, opts)
    panel.strata, panel.level = "MEDIUM", 4
    panel.SetFrameStrata = function(self, value) self.strata = value end
    panel.GetFrameStrata = function() return "MEDIUM" end
    panel.GetFrameLevel = function() return 4 end
    panel.bannerFrame = banner
    panel.SelectTab = function(_, index) self.selected = index end
    return panel
end
function fakeUI:CreateCard(_, opts)
    self.scopes = opts
    local card = widget()
    card.columns = { widget(), widget() }
    return card
end
function fakeUI:CreateConfigDialog(_, opts) self.dialogOpts = opts; return levelFrame() end
-- The shared framework debug page: AB hands it the scope list and its own
-- session state, the framework owns the band, master switch and scope card.
function fakeUI:CreateDebugPage(_, opts)
    self.debugPageOpts = opts
    return widget()
end
-- A debug popout is a regression: the page lives inside the options panel.
function fakeUI:CreateDebugDialog(opts)
    self.debugDialogOpts = opts
    return levelFrame()
end
fakeUI.CreateLabel, fakeUI.CreateButton, fakeUI.CreateSwitch, fakeUI.CreateCheckbox = widget, widget, widget, widget
_G.RGXFramework.GetDesign = function() return { CreateSectionHeader = widget } end
stubAddon:BuildOptionsPanel()
local duel = stubAddon._navButtons[3]
check("real banner paints all ten controls with Duels OFF", #stubAddon._navButtons == 10 and duel.icon.dim == true)
duel:OnClick("LeftButton")
check("OFF tile opens by id", fakeUI.selected == stubAddon._tabIndexById.duels)
local master = ABLogic.SECTION_BY_KEY.duels.master
stubAddon.db[master] = true
stubAddon:RefreshPanel()
check("refresh lights enabled tile", duel.icon.dim == false)
stubAddon.db.enabled = false
stubAddon:RefreshPanel()
check("pause dims enabled tile", duel.icon.dim == true)
capturedPanelOpts.headerAction.onClick()
check("header bug opens the Debug page inside the panel",
    stubAddon._currentPageId == "debug" and fakeUI.selected == stubAddon._tabIndexById.debug)
capturedPanelOpts.headerAction.onClick()
check("the header bug keeps selecting the same page, not a second window",
    fakeUI.selected == stubAddon._tabIndexById.debug and stubAddon.debugDialog == nil)
capturedPanelOpts.tabs[stubAddon._tabIndexById.debug].content(widget())
check("debug content is the shared framework page with AB scopes",
    type(fakeUI.debugPageOpts) == "table" and type(fakeUI.debugPageOpts.scopes) == "table"
        and fakeUI.debugPageOpts.state == stubAddon._debugState)
check("no debug popout window and no Escape dialog are created",
    fakeUI.debugDialogOpts == nil and fakeUI.dialogOpts == nil and #UISpecialFrames == 0)
local debugScopes = fakeUI.debugPageOpts.scopes or {}
check("every debug scope carries a short description", #debugScopes == #ABLogic.SECTIONS)
do
    local described = true
    for _, scope in ipairs(debugScopes) do
        if type(scope.description) ~= "string" or #scope.description == 0 or #scope.description > 60 then
            described = false
        end
    end
    check("debug scope descriptions stay on one line", described)
end
check("debug state is session-local and starts off",
    type(stubAddon._debugState) == "table" and stubAddon._debugState.enabled == false
        and stubAddon.db.debugScopes == nil and stubAddon.db.debugState == nil)
stubAddon:SelectPage("duels")
check("navigation returns from the Debug page to a section",
    stubAddon._currentPageId == "duels" and fakeUI.selected == stubAddon._tabIndexById.duels)
CreateFrame, UISpecialFrames = oldFrame, oldSpecial
_G.RGXFramework.GetUI = oldGetUI

stubAddon.db = {}
for key, value in pairs(defaults) do stubAddon.db[key] = value end
check("blocker off when section off", stubAddon:OptionOn("duels", "blockDuels") == false)
stubAddon.db.duelsOn = true
stubAddon.db.blockDuels = true
check("blocker on when section+option on", stubAddon:OptionOn("duels", "blockDuels") == true)
stubAddon.db.enabled = false
check("global pause overrides sections", stubAddon:OptionOn("duels", "blockDuels") == false)

-- --- Runtime wiring: framework event contract ------------------------------------
-- Framework event callbacks receive the event name first
-- (docs/QUICK-START.md -> RegisterEvent), so a handler that treats argument 1
-- as the payload silently loses the sender identity.
local function freshDB()
    local db = {}
    for key, value in pairs(defaults) do db[key] = value end
    db.stats = {
        duels = 0, partyInvites = 0, friendRequests = 0, trades = 0,
        sharedQuests = 0, readyChecks = 0, chatDuplicates = 0,
        friendSpam = 0, bossEmotes = 0, raidWarnings = 0,
        cinematics = 0, movies = 0,
    }
    return db
end

local friendNames = {}
_G.C_FriendList = {
    GetNumFriends = function() return #friendNames end,
    GetFriendInfoByIndex = function(i) return { name = friendNames[i] } end,
}
_G.IsInGuild = function() return false end
_G.UnitName = function(unit) return unit == "questnpc" and "QuestNPC" or nil end
_G.UnitIsPlayer = function(unit) return unit == "questnpc" end
_G.UnitInParty = function(unit) return unit == "questnpc" end

local cancelledDuels, declinedGroups, declinedQuests, stoppedCinematics = 0, 0, 0, 0
_G.CancelDuel = function() cancelledDuels = cancelledDuels + 1 end
_G.DeclineGroup = function() declinedGroups = declinedGroups + 1 end
_G.DeclineQuest = function() declinedQuests = declinedQuests + 1 end
_G.StopCinematic = function() stoppedCinematics = stoppedCinematics + 1 end
_G.StaticPopup_Hide = function() end

local handlers = {}
stubAddon.RegisterEvent = function(_, event, fn, id) handlers[id or event] = fn end
stubAddon.db = freshDB()
stubAddon:RegisterBlockerEvents()
check("blocker events registered", type(handlers.ab_duel) == "function"
    and type(handlers.ab_partyinvite) == "function"
    and type(handlers.ab_cinematic) == "function"
    and type(handlers.ab_sharedquest) == "function")

stubAddon.db.duelsOn = true
stubAddon.db.blockDuels = true
stubAddon._trustedSets = nil
handlers.ab_duel("DUEL_REQUESTED", "Stranger")
check("enabled duel blocker declines a stranger", cancelledDuels == 1)

friendNames = { "Trusty" }
stubAddon._trustedSets = nil
handlers.ab_duel("DUEL_REQUESTED", "Trusty")
check("friend duel request is exempt", cancelledDuels == 1)

stubAddon.db.duelsOn = false
stubAddon._trustedSets = nil
handlers.ab_duel("DUEL_REQUESTED", "Stranger")
check("disabled duel section does nothing", cancelledDuels == 1)

stubAddon.db.groupsOn = true
stubAddon.db.blockPartyInvites = true
stubAddon._trustedSets = nil
handlers.ab_partyinvite("PARTY_INVITE_REQUEST", "Stranger")
check("enabled group blocker declines a stranger", declinedGroups == 1)
stubAddon._trustedSets = nil
handlers.ab_partyinvite("PARTY_INVITE_REQUEST", "Trusty")
check("friend party invite is exempt", declinedGroups == 1)
handlers.ab_partyinvite("PARTY_INVITE_REQUEST", nil)
check("an unnamed invite passes through with trusted-player exceptions", declinedGroups == 1)
stubAddon.db.blockAll = true
handlers.ab_partyinvite("PARTY_INVITE_REQUEST", nil)
check("Block everyone also covers an unnamed invite", declinedGroups == 2)
stubAddon.db.blockAll = false

local declineGroup, hidePopup = _G.DeclineGroup, _G.StaticPopup_Hide
local hiddenPopups = 0
_G.StaticPopup_Hide = function() hiddenPopups = hiddenPopups + 1 end
_G.DeclineGroup = function() error("decline unavailable") end
handlers.ab_partyinvite("PARTY_INVITE_REQUEST", "Stranger")
check("a failed decline leaves the prompt visible and does not count as a block",
    hiddenPopups == 0 and stubAddon.db.stats.partyInvites == 2)
_G.DeclineGroup, _G.StaticPopup_Hide = declineGroup, hidePopup

stubAddon.db.moviesOn = true
stubAddon.db.skipCinematics = true
handlers.ab_cinematic("CINEMATIC_START", false)
check("non-cancellable cinematic is left alone", stoppedCinematics == 0)
handlers.ab_cinematic("CINEMATIC_START", true)
check("cancellable cinematic is stopped", stoppedCinematics == 1)

stubAddon.db.socialOn = true
stubAddon.db.blockSharedQuests = true
stubAddon._trustedSets = nil
handlers.ab_sharedquest("QUEST_DETAIL")
check("shared quest from a group member is declined", declinedQuests == 1)

-- --- Guildless characters are not "unknown identity" ------------------------------
stubAddon.db = freshDB()
friendNames = {}
stubAddon._trustedSets = nil
local guildlessSets = stubAddon:BuildTrustedSets(true)
check("guildless character has a known empty guild roster", type(guildlessSets.guild) == "table")
check("guildless stranger is not trusted", stubAddon:IsTrusted("Stranger") == false)

_G.IsInGuild = nil
stubAddon._trustedSets = nil
local unknownGuildSets = stubAddon:BuildTrustedSets(true)
check("missing guild API still fails open",
    unknownGuildSets.guild == nil and stubAddon:IsTrusted("Anyone") == true)
_G.IsInGuild = function() return false end

-- --- Chat filter callback contract -------------------------------------------------
-- The client calls filters as (chatFrame, event, text, sender, language,
-- channel, ..., lineID, guid); literal | is ordinary message text.
local chatFrame = {}
local filter = stubAddon:ChatFilterCallback("CHAT_MSG_SAY")
local function chatLine(text, sender, channel, lineID)
    return filter(chatFrame, "CHAT_MSG_SAY", text, sender, "Common", channel, sender, "", 0, 0, channel, 0, lineID, "guid")
end
stubAddon.db = freshDB()
stubAddon.db.chatOn = true
stubAddon.db.dedupeRepeats = true
stubAddon._dedupe = ABLogic.NewDedupeState()
check("first chat line is allowed", chatLine("a|b", "Spammer", "", 101) == nil)
check("identical pipe line is deduped", chatLine("a|b", "Spammer", "", 102) == true)
check("different pipe text is allowed", chatLine("a|b c", "Spammer", "", 103) == nil)
check("same text from another sender is allowed", chatLine("a|b", "Other", "", 104) == nil)
check("link-style pipe text is allowed", chatLine("|Hitem:1|h[X]|h", "Spammer", "", 105) == nil)
check("repeated link-style pipe text is deduped", chatLine("|Hitem:1|h[X]|h", "Spammer", "", 106) == true)

stubAddon.db.hideFriendSpam = true
stubAddon._countedLines = {}
stubAddon._friendOnlinePattern = ABLogic.TemplatePattern("%s has come online.")
stubAddon._friendOfflinePattern = ABLogic.TemplatePattern("%s has gone offline.")
local systemFilter = stubAddon:ChatFilterCallback("CHAT_MSG_SYSTEM")
check("friend online line is hidden",
    systemFilter(chatFrame, "CHAT_MSG_SYSTEM", "Thrall has come online.", "", "Common", "", "", "", 0, 0, "", 0, 201, "guid") == true)
check("unrelated system line is allowed",
    systemFilter(chatFrame, "CHAT_MSG_SYSTEM", "Server restarting soon.", "", "Common", "", "", "", 0, 0, "", 0, 202, "guid") == nil)


-- --- Native settings sync -----------------------------------------------------------
local cvarValues = { Sound_EnablePetSounds = "1", profanityFilter = "0" }
local cvarWrites = {}
_G.C_CVar = {
    GetCVar = function(name) return cvarValues[name] end,
    GetCVarBool = function(name)
        local v = cvarValues[name]
        if v == nil then return nil end
        return v == "1"
    end,
    SetCVar = function(name, value)
        cvarWrites[name] = value
        cvarValues[name] = tostring(value)
        return true
    end,
}
check("ping-sound option hidden where CVar absent", stubAddon:NativeOptionAvailable("mutePingSounds") == false)
check("pet-sound option available where CVar exists", stubAddon:NativeOptionAvailable("mutePetSounds") == true)
stubAddon:SyncNative("mutePetSounds", true)
check("enabling stores prior and sets CVar off",
    stubAddon.db._priorPetSounds == true and cvarValues.Sound_EnablePetSounds == "0")
stubAddon:SyncNative("mutePetSounds", false)
check("disabling restores prior and clears stored prior",
    cvarValues.Sound_EnablePetSounds == "1" and stubAddon.db._priorPetSounds == nil)
stubAddon:SyncNative("profanityFilter", true)
check("profanity enable stores prior false and sets 1",
    stubAddon.db._priorProfanityFilter == false and cvarValues.profanityFilter == "1")
stubAddon:SyncNative("profanityFilter", false)
check("profanity disable restores prior false",
    cvarValues.profanityFilter == "0" and stubAddon.db._priorProfanityFilter == nil)

print(string.format("\n%d passed, %d failed", passes, failures))
os.exit(failures > 0 and 1 or 0)
