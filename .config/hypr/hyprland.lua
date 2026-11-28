-- Hyprland Lua config (migrated from hyprland.conf)
-- Since Hyprland 0.55, hyprlang (.conf) is deprecated in favor of lua.
-- Docs: https://wiki.hypr.land/Configuring/Start/

-- You can (and should!!) split this configuration into multiple files
-- Create your files separately and then require them like this:
-- require("myColors")

------------------
---- MONITORS ----
------------------

-- See https://wiki.hypr.land/Configuring/Basics/Monitors/
-- Display management is done natively in Lua (no kanshi / bash scripts):
--   * São Paulo office: LG ULTRAWIDE (3440x1440) - working profile
--   * Curitiba office:  LG HDR WFHD   (2560x1080) - working profile
--   * TV (HDMI):        any other display - native mode, no streaming variant
--   * Streaming:        16:9 modes on the LG externals (SUPER + O)
--   * Lid closed:       eDP-1 disabled, external monitor only (just the TV)
--   * Lid open:         eDP-1 + external (two monitors)
--   * No external:      eDP-1 only

-- NOTE: these are globals (not locals) on purpose: it lets you exercise the
-- exact runtime code paths from a shell via `hyprctl eval`, e.g.:
--   hyprctl eval 'apply_monitors()'
--   hyprctl eval 'monitor_connected = function(sub) return false end; apply_monitors()'
--   hyprctl reload   # restores the real functions after monkey-patching

-- Hand-tuned profiles. Only the two LG externals need one: everything else
-- (the TV, a projector, a borrowed monitor) is driven generically by
-- profile_for() below at its own preferred mode. Add an entry here only when a
-- display needs a specific mode or fractional scale.
PROFILES = {
    eDP      = { output = "eDP-1", mode = "preferred", position = "auto", scale = 1.6 },
    sp       = { output = "desc:LG Electronics LG ULTRAWIDE 209AZPU4U744", mode = "3440x1440@84.96", position = "auto", scale = 1.333333 },
    sp16_9   = { output = "desc:LG Electronics LG ULTRAWIDE 209AZPU4U744", mode = "2560x1440@120",   position = "auto", scale = 1.333333 },
    ctb      = { output = "desc:LG Electronics LG HDR WFHD 0x01010101",     mode = "2560x1080@74.99", position = "auto", scale = 1.333333 },
    ctb16_9  = { output = "desc:LG Electronics LG HDR WFHD 0x01010101",     mode = "1920x1080@60",    position = "auto", scale = 1.333333 },
}

STREAMING = false

function monitor_connected(sub)
    for _, m in ipairs(hl.get_monitors()) do
        if m.description and m.description:find(sub, 1, true) then
            return true
        end
    end
    return false
end

-- Profile for one connected monitor, keyed by description so the rule follows
-- the display across ports (falling back to the connector name when a display
-- reports no EDID string at all). Returns the profile plus whether it came from
-- the hand-tuned table above.
--
-- Anything that is not one of the LG panels -- the TV, a projector, a borrowed
-- monitor -- is used at its own preferred mode with scale 1: a 1080p panel
-- needs no fractional scaling, and `preferred` means we never guess at the
-- resolution/refresh a new display wants. A 4K TV would want a larger scale;
-- give it a PROFILES entry if that ever comes up.
--
-- TV audio rides the same cable through the Radeon HDMI codec (card 0), sink
-- alsa_output.pci-0000_03_00.1.HiFi__HDMI2__sink. It only exists while that
-- card is on the "HiFi" profile, which WirePlumber remembers; it then becomes
-- the default sink with the TV connected and the laptop speakers come back when
-- it is unplugged. If it ever comes up silent, re-apply by hand and adjust the
-- level from the bar (click -> pavucontrol):
--   pactl set-card-profile alsa_card.pci-0000_03_00.1 HiFi
--   pactl set-default-sink alsa_output.pci-0000_03_00.1.HiFi__HDMI2__sink
function profile_for(m)
    local desc = m.description or ""
    if desc:find("LG ULTRAWIDE", 1, true) then
        return STREAMING and PROFILES.sp16_9 or PROFILES.sp, true
    end
    if desc:find("LG HDR WFHD", 1, true) then
        return STREAMING and PROFILES.ctb16_9 or PROFILES.ctb, true
    end
    return {
        output   = desc ~= "" and ("desc:" .. desc) or m.name,
        mode     = "preferred",
        position = "auto",
        scale    = 1,
        disabled = false,
    }, false
end

-- The external display to drive: every output except the internal panel counts
-- as external, whatever it reports. A hand-tuned LG panel wins when several
-- displays are connected at once, so plugging the TV in next to an office
-- monitor keeps the office profile on top. Returns nil when nothing but eDP-1 is
-- connected.
function external_monitor()
    local fallback
    for _, m in ipairs(hl.get_monitors()) do
        if m.name ~= PROFILES.eDP.output then
            local profile, known = profile_for(m)
            if known then
                return profile
            end
            fallback = fallback or profile
        end
    end
    return fallback
end

function lid_closed()
    local f = io.open("/proc/acpi/button/lid/LID0/state", "r")
    if not f then
        return false
    end
    local s = f:read("*a")
    f:close()
    return s ~= nil and s:find("closed") ~= nil
end

-- Quickshell creates one PanelWindow per screen (Quickshell.screens Variants
-- in ~/.config/quickshell/shell.qml), so it handles monitor hotplug natively.
-- Spawn it once at startup and never restart it on monitor/lid changes.
-- Config hot-reloads on save; check `qs log` for runtime errors.

-- hl.monitor() merges with the existing rule for an output, so `disabled`
-- must always be passed explicitly on both branches.
function apply_monitors()
    local ext = external_monitor()

    if ext then
        hl.monitor(ext)
        if lid_closed() then
            hl.monitor({ output = PROFILES.eDP.output, disabled = true })
        else
            hl.monitor({ output = PROFILES.eDP.output, mode = "preferred", position = "auto", scale = 1.6, disabled = false })
        end
    else
        hl.monitor({ output = PROFILES.eDP.output, mode = "preferred", position = "auto", scale = 1.6, disabled = false })
    end

    -- Arm the layer-surface nudge (see below) for the next layout change.
    layer_nudge_targets = { PROFILES.eDP.output }
    if ext then
        layer_nudge_targets[#layer_nudge_targets + 1] = ext.output
    end
    layer_nudge_pending = true
end

-- WORKAROUND for Hyprland <= 0.56.2, fixed upstream by ab2d313b ("monitor: fix
-- layer arrangement on layout changes", released in 0.57): when a rule change
-- moves *other* monitors (e.g. disabling eDP-1 on lid close reflows the
-- external from x=1600 to x=0), Hyprland only re-arranges layer surfaces for
-- monitors whose rule changed. Layer surfaces on the moved monitor (quickshell
-- bar, already mapped, correctly sized) keep their old global x and end up
-- hanging off the screen edge. Re-applying a monitor's rule with its *settled*
-- explicit position counts as a soft rule change, making Hyprland re-run
-- arrangeLayersForMonitor for that monitor without moving it. The explicit
-- position is replaced by the profile's `position = "auto"` on the next
-- apply_monitors(), so the rule table self-heals.
-- Remove this workaround once Hyprland >= 0.57 is installed.
function nudge_layer_arrangement(selectors)
    for _, selector in ipairs(selectors) do
        for _, m in ipairs(hl.get_monitors()) do
            local matches
            if selector:sub(1, 5) == "desc:" then
                matches = m.description ~= nil and m.description:find(selector:sub(6), 1, true) ~= nil
            else
                matches = m.name == selector
            end
            if matches then
                hl.monitor({ output = selector, position = m.x .. "x" .. m.y })
                break
            end
        end
    end
end

hl.on("monitor.layout_changed", function()
    if not layer_nudge_pending then
        return
    end
    layer_nudge_pending = false
    nudge_layer_arrangement(layer_nudge_targets)
end)

-- Re-apply on hotplug, after reloads, and shortly after startup
-- (monitors may still be enumerating when hyprland.start fires).
hl.on("monitor.added", apply_monitors)
hl.on("monitor.removed", apply_monitors)
hl.on("config.reloaded", apply_monitors)
hl.on("hyprland.start", function()
    hl.timer(function()
        apply_monitors()
        hl.exec_cmd("quickshell -n")
    end, { timeout = 1500, type = "oneshot" })
end)


---------------------
---- MY PROGRAMS ----
---------------------

-- Set programs that you use
local terminal    = "ghostty"
local fileManager = "thunar"
local menu        = "wofi --show drun"


-------------------
---- AUTOSTART ----
-------------------

-- See https://wiki.hypr.land/Configuring/Basics/Autostart/
-- hl.exec_cmd() spawns an async process, no need for "& disown"
hl.on("hyprland.start", function()
  hl.exec_cmd("waybar_timer serve")
  hl.exec_cmd("wlsunset -l -23.606985318693937 -L -46.64212671937147 -t 4500 -T 6500")
  hl.exec_cmd("fcitx5")
  hl.exec_cmd("hypridle")
  hl.exec_cmd("~/bin/power-mode-boot")
end)


-------------------------------
---- ENVIRONMENT VARIABLES ----
-------------------------------

-- See https://wiki.hypr.land/Configuring/Advanced-and-Cool/Environment-variables/

hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("QT_IM_MODULE", "fcitx")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("ANKI_WAYLAND", "1")
hl.env("GDK_SCALE", "1.6")
hl.env("XDG_DATA_DIRS", "/var/lib/flatpak/exports/share:/home/wilsonn/.local/share/flatpak/exports/share:/usr/share:/usr/local/share")


-----------------------
---- LOOK AND FEEL ----
-----------------------

-- Refer to https://wiki.hypr.land/Configuring/Basics/Variables/
hl.config({
    xwayland = {
        force_zero_scaling = true,
    },

    -- Hyprland 0.57 offers HDR to clients whenever a display reports HDR
    -- support, and cm_auto_hdr then flips the output to HDR when an app goes
    -- fullscreen. On the LG panels here that is a full modeset: the screen
    -- blanks and comes back green/washed out (the monitor re-negotiates its
    -- picture profile). Keep auto-HDR off; re-enable if we ever want
    -- fullscreen HDR video.
    -- Upstream: https://github.com/hyprwm/Hyprland/discussions/16756
    render = {
        cm_auto_hdr = 0,
        -- Lets the monitor switch its own picture profile on content-type
        -- changes. The wiki warns this "may result in a black screen during
        -- the switch", which is the other half of the fullscreen blink.
        send_content_type = false,
    },

    general = {
        gaps_in  = 5,
        gaps_out = 20,

        border_size = 2,

        col = {
            active_border   = { colors = { "rgba(33ccffee)", "rgba(00ff99ee)" }, angle = 45 },
            inactive_border = "rgba(595959aa)",
        },

        -- Set to true to enable resizing windows by clicking and dragging on borders and gaps
        resize_on_border = false,

        -- Please see https://wiki.hypr.land/Configuring/Advanced-and-Cool/Tearing/ before you turn this on
        allow_tearing = false,

        layout = "dwindle",
    },

    decoration = {
        rounding       = 10,
        rounding_power = 2,

        -- Change transparency of focused and unfocused windows
        active_opacity   = 1.0,
        inactive_opacity = 1.0,

        shadow = {
            enabled      = true,
            range        = 4,
            render_power = 3,
            color        = 0xee1a1a1a,
        },

        blur = {
            enabled  = true,
            size     = 3,
            passes   = 1,
            vibrancy = 0.1696,
        },
    },

    animations = {
        enabled = true,
    },

    dwindle = {
        -- pseudotile removed in v0.55.0 - no longer a config option
        preserve_split = true, -- You probably want this
    },

    master = {
        new_status = "master",
    },

    misc = {
        force_default_wallpaper = -1,    -- Set to 0 or 1 to disable the anime mascot wallpapers
        disable_hyprland_logo   = false, -- If true disables the random hyprland logo / anime girl background. :(
    },
})

-- Default curves and animations, see https://wiki.hypr.land/Configuring/Advanced-and-Cool/Animations/
hl.curve("easeOutQuint",   { type = "bezier", points = { {0.23, 1},    {0.32, 1}    } })
hl.curve("easeInOutCubic", { type = "bezier", points = { {0.65, 0.05}, {0.36, 1}    } })
hl.curve("linear",         { type = "bezier", points = { {0, 0},       {1, 1}       } })
hl.curve("almostLinear",   { type = "bezier", points = { {0.5, 0.5},   {0.75, 1}    } })
hl.curve("quick",          { type = "bezier", points = { {0.15, 0},    {0.1, 1}     } })

hl.animation({ leaf = "global",        enabled = true,  speed = 10,   bezier = "default" })
hl.animation({ leaf = "border",        enabled = true,  speed = 5.39, bezier = "easeOutQuint" })
hl.animation({ leaf = "windows",       enabled = true,  speed = 4.79, bezier = "easeOutQuint" })
hl.animation({ leaf = "windowsIn",     enabled = true,  speed = 4.1,  bezier = "easeOutQuint", style = "popin 87%" })
hl.animation({ leaf = "windowsOut",    enabled = true,  speed = 1.49, bezier = "linear",       style = "popin 87%" })
hl.animation({ leaf = "fadeIn",        enabled = true,  speed = 1.73, bezier = "almostLinear" })
hl.animation({ leaf = "fadeOut",       enabled = true,  speed = 1.46, bezier = "almostLinear" })
hl.animation({ leaf = "fade",          enabled = true,  speed = 3.03, bezier = "quick" })
hl.animation({ leaf = "layers",        enabled = true,  speed = 3.81, bezier = "easeOutQuint" })
hl.animation({ leaf = "layersIn",      enabled = true,  speed = 4,    bezier = "easeOutQuint", style = "fade" })
hl.animation({ leaf = "layersOut",     enabled = true,  speed = 1.5,  bezier = "linear",       style = "fade" })
hl.animation({ leaf = "fadeLayersIn",  enabled = true,  speed = 1.79, bezier = "almostLinear" })
hl.animation({ leaf = "fadeLayersOut", enabled = true,  speed = 1.39, bezier = "almostLinear" })
hl.animation({ leaf = "workspaces",    enabled = true,  speed = 1.94, bezier = "almostLinear", style = "fade" })
hl.animation({ leaf = "workspacesIn",  enabled = true,  speed = 1.21, bezier = "almostLinear", style = "fade" })
hl.animation({ leaf = "workspacesOut", enabled = true,  speed = 1.94, bezier = "almostLinear", style = "fade" })


---------------
---- INPUT ----
---------------

hl.config({
    input = {
        kb_layout  = "us",
        kb_variant = "intl",
        kb_model   = "",
        kb_options = "",
        kb_rules   = "",

        follow_mouse = 1,

        sensitivity = 0, -- -1.0 - 1.0, 0 means no modification.

        touchpad = {
            natural_scroll = false,
            -- Keep the touchpad usable while typing (e.g. moving the cursor
            -- with a key held down). Hyprland/libinput defaults this to true.
            disable_while_typing = false,
        },
    },
})

hl.gesture({
    fingers = 3,
    direction = "horizontal",
    action = "workspace"
})

-- Example per-device config
-- See https://wiki.hypr.land/Configuring/Advanced-and-Cool/Devices/ for more
hl.device({
    name        = "epic-mouse-v1",
    sensitivity = -0.5,
})


---------------------
---- KEYBINDINGS ----
---------------------

local mainMod = "SUPER" -- Sets "Windows" key as main modifier

-- The `description` option feeds the quickshell keyboard-shortcuts overlay
-- (SUPER + slash). Format: "Group · Label"; the widget groups by the prefix.
-- Binds without a description are skipped by the overlay.

-- Example binds, see https://wiki.hypr.land/Configuring/Basics/Binds/ for more
hl.bind(mainMod .. " + RETURN", hl.dsp.exec_cmd(terminal), { description = "Apps · Terminal" })
hl.bind(mainMod .. " + SHIFT + C", hl.dsp.window.close(), { description = "Windows · Close window" })
hl.bind(mainMod .. " + M", hl.dsp.exec_cmd("pavucontrol"), { description = "Apps · Volume mixer" })
hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(fileManager), { description = "Apps · File manager" })
hl.bind(mainMod .. " + V", hl.dsp.window.float({ action = "toggle" }), { description = "Windows · Toggle floating" })
hl.bind(mainMod .. " + R", hl.dsp.exec_cmd(menu), { description = "Apps · App launcher" })
hl.bind(mainMod .. " + P", hl.dsp.window.pseudo(), { description = "Windows · Toggle pseudo-tile" }) -- dwindle
hl.bind(mainMod .. " + down", hl.dsp.layout("togglesplit"), { description = "Windows · Toggle split direction" })
hl.bind(mainMod .. " + T", hl.dsp.window.pin(), { description = "Windows · Pin window" })
hl.bind(mainMod .. " + B", hl.dsp.exec_cmd("brave"), { description = "Apps · Browser" })
hl.bind(mainMod .. " + SHIFT + B", hl.dsp.exec_cmd('brave "https://www.bing.com/images/search?q=$(wl-paste -p | jq -sRr @uri)"'), { description = "Apps · Reverse image search" })

-- Screen OCR (Japanese via Google Lens): ~/bin/ocr-lens -> ~/.dotfiles/bin/ocr-lens.
-- Fresh-install dependencies are listed in that script's header (owocr tool + slurp/grim/wl-clipboard).
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.exec_cmd("ocr-lens"), { description = "Capture · OCR region (Japanese)" })
hl.bind("Print", hl.dsp.exec_cmd("hyprshot -m region"), { description = "Capture · Screenshot region" })
hl.bind(mainMod .. " + W", hl.dsp.exec_cmd("rofi -show window"), { description = "Apps · Window switcher" })
hl.bind(mainMod .. " + L", hl.dsp.exec_cmd("sleep 1 && systemctl suspend"), { description = "System · Suspend" })
hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen(), { description = "Windows · Toggle fullscreen" })

-- Window group keybinds
hl.bind(mainMod .. " + G", hl.dsp.group.toggle(), { description = "Groups · Toggle group" })
hl.bind(mainMod .. " + Tab", hl.dsp.group.next(), { description = "Groups · Next in group" })
hl.bind(mainMod .. " + SHIFT + Tab", hl.dsp.group.prev(), { description = "Groups · Previous in group" })
hl.bind(mainMod .. " + SHIFT + G", hl.dsp.window.move({ out_of_group = true }), { description = "Groups · Remove window from group" })
hl.bind(mainMod .. " + CTRL + G", hl.dsp.group.lock(), { description = "Groups · Lock group" })

-- Ames
hl.bind(mainMod .. " + SHIFT + D", hl.dsp.exec_cmd("bash /home/wilsonn/bin/ames.sh -s"), { description = "Capture · Add screenshot to Anki" })
hl.bind(mainMod .. " + SHIFT + A", hl.dsp.exec_cmd("bash /home/wilsonn/bin/ames.sh -r"), { description = "Capture · Toggle Anki recording" })
hl.bind(mainMod .. " + SHIFT + Z", hl.dsp.exec_cmd("bash /home/wilsonn/bin/ames.sh -c"), { description = "Capture · Add clipboard to Anki" })

-- Move focus with mainMod + arrow keys
hl.bind(mainMod .. " + h", hl.dsp.focus({ direction = "l" }), { description = "Focus · Left" })
hl.bind(mainMod .. " + j", hl.dsp.focus({ direction = "r" }), { description = "Focus · Right" })
hl.bind(mainMod .. " + k", hl.dsp.focus({ direction = "u" }), { description = "Focus · Up" })
hl.bind(mainMod .. " + l", hl.dsp.focus({ direction = "d" }), { description = "Focus · Down" })

-- Switch workspaces with mainMod + [0-9]
-- Move active window to a workspace with mainMod + SHIFT + [0-9]
for i = 1, 10 do
    local key = i % 10 -- 10 maps to key 0
    hl.bind(mainMod .. " + " .. key,         hl.dsp.focus({ workspace = i }), { description = "Workspaces · Go to " .. i })
    hl.bind(mainMod .. " + SHIFT + " .. key, hl.dsp.window.move({ workspace = i }), { description = "Workspaces · Move window to " .. i })
end
hl.bind("F8", hl.dsp.focus({ workspace = 8 }), { description = "Workspaces · Go to 8 (F8)" })
hl.bind("F9", hl.dsp.focus({ workspace = 9 }), { description = "Workspaces · Go to 9 (F9)" })

-- Example special workspace (scratchpad)
hl.bind(mainMod .. " + Y", hl.dsp.workspace.toggle_special("magic"), { description = "Workspaces · Toggle scratchpad" })
hl.bind(mainMod .. " + SHIFT + Y", hl.dsp.window.move({ workspace = "special:magic" }), { description = "Workspaces · Move to scratchpad" })

-- Scroll through existing workspaces with mainMod + scroll
hl.bind(mainMod .. " + mouse_down", hl.dsp.focus({ workspace = "e+1" }), { description = "Workspaces · Next workspace" })
hl.bind(mainMod .. " + mouse_up",   hl.dsp.focus({ workspace = "e-1" }), { description = "Workspaces · Previous workspace" })

-- Move/resize windows with mainMod + LMB/RMB and dragging
hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(),   { mouse = true, description = "Windows · Drag window (mouse)" })
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true, description = "Windows · Resize window (mouse)" })

-- Laptop multimedia keys for volume and LCD brightness
hl.bind("XF86AudioRaiseVolume",   hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+"),  { locked = true, repeating = true, description = "Media · Volume up" })
hl.bind("XF86AudioLowerVolume",   hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),  { locked = true, repeating = true, description = "Media · Volume down" })
hl.bind("XF86AudioMute",          hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true, repeating = true, description = "Media · Mute output" })
hl.bind("XF86AudioMicMute",       hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"), { locked = true, repeating = true, description = "Media · Mute microphone" })
hl.bind("XF86MonBrightnessUp",    hl.dsp.exec_cmd("brightnessctl s 10%+"),                       { locked = true, repeating = true, description = "Media · Brightness up" })
hl.bind("XF86MonBrightnessDown",  hl.dsp.exec_cmd("brightnessctl s 10%-"),                       { locked = true, repeating = true, description = "Media · Brightness down" })

-- Requires playerctl
hl.bind("XF86AudioNext",  hl.dsp.exec_cmd("playerctl next"),       { locked = true, description = "Media · Next track" })
hl.bind("XF86AudioPause", hl.dsp.exec_cmd("playerctl play-pause"), { locked = true, description = "Media · Play/pause" })
hl.bind("XF86AudioPlay",  hl.dsp.exec_cmd("playerctl play-pause"), { locked = true, description = "Media · Play/pause" })
hl.bind("XF86AudioPrev",  hl.dsp.exec_cmd("playerctl previous"),   { locked = true, description = "Media · Previous track" })

-- Toggle streaming 16:9 mode on the LG external monitors. Only those two have a
-- 16:9 variant: the TV (and anything else generic) is already native 16:9, so
-- with just the TV connected this bind only reports that nothing changed.
hl.bind(mainMod .. " + O", function()
    if not (monitor_connected("LG ULTRAWIDE") or monitor_connected("LG HDR WFHD")) then
        hl.notification.create({ text = "Streaming mode: no LG external connected", timeout = 3000, icon = "ok" })
        return
    end
    STREAMING = not STREAMING
    hl.notification.create({ text = STREAMING and "External monitor: 16:9 streaming mode" or "External monitor: native mode", timeout = 3000, icon = "ok" })
    apply_monitors()
end, { description = "System · Toggle streaming 16:9" })

-- Keyboard-shortcuts overlay (quickshell): modal cheat sheet above everything.
-- Same bind toggles it closed; Esc or clicking the backdrop also closes it.
hl.bind(mainMod .. " + slash", hl.dsp.exec_cmd("qs ipc call shortcuts toggle"), { description = "System · Keyboard shortcuts" })

-- Lid switch: closed -> external only, open -> both monitors
hl.bind("switch:on:Lid Switch", apply_monitors, { locked = true })
hl.bind("switch:off:Lid Switch", apply_monitors, { locked = true })


--------------------------------
---- WINDOWS AND WORKSPACES ----
--------------------------------

-- See https://wiki.hypr.land/Configuring/Basics/Window-Rules/
-- and https://wiki.hypr.land/Configuring/Basics/Workspace-Rules/

-- YouTube floating window in bottom-right corner
hl.window_rule({
    name  = "youtube-float",
    match = { class = "^(.*thorium.*)$", title = "^(.*YouTube.*)$" },
    float = true,
    size  = { 640, 360 },
    move  = { "monitor_w - 660", "monitor_h - 380" },
    pin   = true,
})

-- Browser Picture-in-Picture: float and pin (Chromium/Firefox title variants)
hl.window_rule({
    name  = "picture-in-picture",
    match = { title = "^([Pp]icture[-\\s]?[Ii]n[-\\s]?[Pp]icture)(.*)$" },
    float = true,
    pin   = true,
})

-- Ignore maximize requests from apps. You'll probably like this.
hl.window_rule({
    name            = "suppress-maximize-events",
    match           = { class = ".*" },
    suppress_event  = "maximize",
})

-- Fix some dragging issues with XWayland (small invisible windows used for drag operations)
hl.window_rule({
    name  = "fix-xwayland-drags",
    match = {
        class      = "^$",
        title      = "^$",
        xwayland   = true,
        float      = true,
        fullscreen = false,
        pin        = false,
    },

    no_focus = true,
})

-- Fix drag-and-drop in Ardour (and similar XWayland apps) by preventing initial focus stealing
hl.window_rule({
    name             = "ardour-no-initial-focus",
    match            = { class = "^(Ardour.*)$" },
    no_initial_focus = true,
})

-- Tracker: normal launches open on the current workspace.
-- The persistent special workspace stays available for development runs.
-- To route dev builds to the hidden scratchpad again, either uncomment the
-- window_rule below (then `hyprctl reload`), or move one window manually:
--   hyprctl dispatch 'hl.dsp.window.move({ workspace = "special:tracker", follow = false, window = "class:^(tracker)$" })'
-- and show/hide it with:
--   hyprctl dispatch 'hl.dsp.workspace.toggle_special("tracker")'
-- The " silent" suffix is required: without it, mapping a window into a special
-- workspace calls setSpecialWorkspace() and shows it (scratchpad behaviour).
hl.workspace_rule({
    workspace  = "special:tracker",
    persistent = true,
})

--[[
hl.window_rule({
    name             = "tracker-dev-workspace",
    match            = { class = "^(tracker)$" },
    workspace        = "special:tracker silent",
    no_initial_focus = true,
})
--]]

-- vinland-ui showroom, examples and their hot-reload host: open on a hidden
-- special workspace so dev/test runs never steal focus or cover a game.
-- Under vui-hot the app id is the package name (e.g. "counter"), so the
-- examples are listed by name.
-- Show/hide with: hyprctl dispatch 'hl.dsp.workspace.toggle_special("vinland")'
hl.workspace_rule({
    workspace  = "special:vinland",
    persistent = true,
})

hl.window_rule({
    name             = "vinland-showroom-dev-workspace",
    match            = { class = "^(showroom|vinland-showroom|vui-hot.*|counter|hello|textcompare)$" },
    workspace        = "special:vinland silent",
    no_initial_focus = true,
})

-- DreamCraft dev lane (bin/dreamcraft-dev, "DEV - " title): agent runs open on a
-- hidden special workspace so they never steal focus or cover a game. The stable
-- build (bin/dreamcraft) still opens normally.
-- Show/hide with: hyprctl dispatch 'hl.dsp.workspace.toggle_special("dreamcraft")'
hl.workspace_rule({
    workspace  = "special:dreamcraft",
    persistent = true,
})

hl.window_rule({
    name             = "dreamcraft-dev-workspace",
    match            = { title = "^(DEV - DreamCraft.*)$" },
    workspace        = "special:dreamcraft silent",
    no_initial_focus = true,
})

-- reload-test-1
-- reload-test-2
