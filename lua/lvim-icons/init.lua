-- lvim-icons: the single icon provider for the lvim-tech set — filename / extension /
-- filetype / filesystem-kind → { glyph, hl, color, width }. A curated Nerd Font data set
-- whose colours come from the LIVE lvim-utils palette (not hardcoded per icon), with a second
-- render mode (svg) that draws each icon from its SVG as a small terminal image through kitty
-- unicode placeholders (see svg.lua), falling back to nerd mode where the terminal cannot show
-- them. Every other lvim-tech plugin resolves its file/ft icons here (soft dependency: consumers
-- pcall-require and degrade to one glyph).
--
-- The resolver returns `width` (1 for a font glyph, 2 for an image) so every consumer aligns
-- columns from it, and `image` so it knows the icon must be painted through its `hl`. Colours self-theme: the role
-- groups and any brand groups re-derive on ColorScheme / palette sync via the bound factories.
--
--   require("lvim-icons").get("init.lua")              -- → { glyph, hl, color, width, name }
--   require("lvim-icons").get(path, { filetype = ft }) -- filetype hint when the name is weak
--   require("lvim-icons").by_extension("rs")           -- direct table lookups
--   :LvimIcons                                          -- searchable gallery (yank a glyph)
--
---@module "lvim-icons"

local config = require("lvim-icons.config")
local resolve = require("lvim-icons.resolve")
local highlights = require("lvim-icons.highlights")
local svg = require("lvim-icons.svg")
local hl = require("lvim-utils.highlight")
local merge = require("lvim-utils.utils").merge

local M = {}

---@type boolean  one-time setup (highlight binds, command) done
local registered = false

-- ── public resolver API ─────────────────────────────────────────────────────

--- Resolve an icon for a path or bare filename through the full lookup chain
--- (filename → extension → filetype → default). Always returns a renderable result.
---@param name string  a path or bare filename
---@param opts { filetype?: string, kind?: string, color_mode?: string, font?: boolean }?  filetype/kind hints; a per-call colour-mode override ("theme"|"brand"|"theme_brand"); `font = true` → always the font glyph (for a caller that paints the icon in a colour of its own)
---@return LvimIconResult
function M.get(name, opts)
    local target = { name = name, filetype = opts and opts.filetype, kind = opts and opts.kind }
    return resolve.materialise(resolve.spec_for(name, opts), opts, target)
end

--- Direct extension lookup (no chain), e.g. `by_extension("tsx")`.
---@param ext string
---@param opts { color_mode?: string }?
---@return LvimIconResult
function M.by_extension(ext, opts)
    return resolve.by_extension(ext, opts)
end

--- Direct filename lookup (no chain), e.g. `by_filename("Cargo.toml")`.
---@param filename string
---@param opts { color_mode?: string }?
---@return LvimIconResult
function M.by_filename(filename, opts)
    return resolve.by_filename(filename, opts)
end

--- Direct filetype lookup (no chain), e.g. `by_filetype("help")`.
---@param ft string
---@param opts { color_mode?: string }?
---@return LvimIconResult
function M.by_filetype(ft, opts)
    return resolve.by_filetype(ft, opts)
end

--- Direct filesystem-kind lookup (directory/directory_open/symlink/executable/…).
---@param kind string
---@param opts { color_mode?: string }?
---@return LvimIconResult
function M.by_kind(kind, opts)
    return resolve.by_kind(kind, opts)
end

--- A UI icon (not a file / folder) for the caller's Nerd `opts.glyph`: in "material" mode an image of that
--- glyph filled with the colour of `opts.hl` (or `opts.color`); otherwise the glyph and group as given.
--- See lvim-icons.ui.
---@param opts { glyph: string, hl?: string, color?: string }
---@return LvimIconResult
function M.ui(opts)
    return require("lvim-icons.ui").get(opts)
end

--- A tree guide line as an image (centred under a 2-cell icon, full cell height), in the colour of `opts.hl`,
--- in every mode where the terminal shows images; nil otherwise. See lvim-icons.ui.guide.
---@param opts { hl?: string, color?: string }
---@return LvimIconResult?
function M.guide(opts)
    return require("lvim-icons.ui").guide(opts)
end

--- Every icon, materialised — for consumers building their own gallery/audit.
---@return LvimIconResult[]
function M.all()
    local out = {}
    for _, spec in pairs(resolve.all_specs()) do
        out[#out + 1] = resolve.materialise(spec)
    end
    table.sort(out, function(a, b)
        return a.name < b.name
    end)
    return out
end

--- The effective render mode after fallback resolution ("nerd", "mix" or "material"). For consumers /
--- health that need to know what is actually being emitted.
---@return "nerd"|"mix"|"material"
function M.active_mode()
    return svg.active_mode()
end

--- A lookup map keyed by data-table KEY (extension / filename / filetype), each entry
--- materialised — for consumers that need the WHOLE table at once (e.g. building a static
--- key→glyph map for an fzf awk transformer) rather than resolving one name at a time.
---@param opts { color_mode?: string }?  per-call colour-mode override ("theme"|"brand"|"theme_brand")
---@return table<string, { icon: string, color: string, hl: string, name: string }>
function M.get_icons(opts)
    local T = resolve.tables()
    local out = {}
    for _, key in ipairs({ "extensions", "filenames", "filetypes" }) do
        for k, spec in pairs(T[key]) do
            local r = resolve.materialise(spec, opts)
            out[k] = { icon = r.glyph, color = r.color, hl = r.hl, name = r.name }
        end
    end
    return out
end

-- ── overrides ────────────────────────────────────────────────────────────────

--- Merge user additions / overrides into the live data tables (same shape as the built-ins).
--- Called by setup() with config.overrides, and available at runtime for late additions.
---@param overrides LvimIconsOverrides
---@return nil
function M.override(overrides)
    if not overrides then
        return
    end
    local T = resolve.tables()
    -- `special` = the kind icons (directory/symlink/executable/…); mergeable too, so a user can
    -- recolour or reglyph them without editing data files (config.default is already merge-reachable).
    for _, key in ipairs({ "extensions", "filenames", "filetypes", "special" }) do
        if type(overrides[key]) == "table" then
            merge(T[key], overrides[key])
        end
    end
end

-- ── gallery command ──────────────────────────────────────────────────────────

--- Open the searchable icon gallery through the canonical lvim-ui picker. Each row shows the
--- glyph + its name; confirming yanks the glyph to the unnamed and `+` registers (handy when
--- authoring another plugin's UI). Never a raw float / vim.ui.* — canon.
---@return nil
function M.gallery()
    local ok, ui = pcall(require, "lvim-ui")
    if not ok then
        vim.notify("lvim-icons: lvim-ui is required for the gallery", vim.log.levels.WARN)
        return
    end
    local icons = M.all()
    ---@type { label: string, icon: string, glyph: string }[]
    local items = {}
    for _, it in ipairs(icons) do
        items[#items + 1] = { label = it.name, icon = it.glyph, glyph = it.glyph }
    end
    ui.select({
        title = "Icons",
        items = items,
        callback = function(confirmed, index)
            if not confirmed or not index then
                return
            end
            local glyph = items[index].glyph
            vim.fn.setreg('"', glyph)
            vim.fn.setreg("+", glyph)
            vim.notify(("lvim-icons: yanked %s (%s)"):format(glyph, items[index].label))
        end,
    })
end

-- ── live mode switch ─────────────────────────────────────────────────────────

local MODES = { nerd = true, mix = true, material = true }

--- The configured render mode.
---@return "nerd"|"mix"|"material"
function M.mode()
    return svg.mode()
end

--- Switch the render mode LIVE — no restart: every icon asked for from now on follows it, and
--- `User LvimIconsMode` (data = { mode, previous }) tells every view to draw its icons again. lvim-ui panels,
--- the bars and the lvim-tech plugins listen to it.
---@param mode "nerd"|"mix"|"material"
---@return boolean ok
function M.set_mode(mode)
    if not MODES[mode] then
        vim.notify(("lvim-icons: unknown mode %q (nerd | mix | material)"):format(tostring(mode)), vim.log.levels.WARN)
        return false
    end
    local previous = svg.mode()
    if previous == mode then
        return true
    end
    config.mode = mode
    vim.api.nvim_exec_autocmds("User", { pattern = "LvimIconsMode", data = { mode = mode, previous = previous } })
    -- Not during startup: nothing is on screen yet, and a forced redraw there paints the empty buffer and
    -- its bars one frame before the editor (or a start screen) is ready.
    if vim.v.vim_did_enter == 1 then
        vim.cmd("redrawstatus! | redrawtabline")
    end
    return true
end

-- ── setup ────────────────────────────────────────────────────────────────────

--- Merge user options into the live config, apply overrides, bind the self-theming highlight
--- factories and register `:LvimIcons`. Optional — the font-mode defaults work without it.
---@param opts LvimIconsConfig?
---@return nil
function M.setup(opts)
    if opts then
        merge(config, opts)
    end
    M.override(config.overrides)
    -- `svg.dir` / `svg.fill` may have changed: resolve the SVG paths and the image size again
    svg.reset()
    require("lvim-icons.image").invalidate()

    if registered then
        return
    end
    registered = true

    -- Self-theme: role groups + any brand groups re-derive on ColorScheme / palette sync.
    hl.setup()
    hl.bind(highlights.build)
    hl.bind(highlights.build_brands)
    -- the Material set into the shared place (~/.local/share/lvim-icons/material), when it is missing there or
    -- older — lvim-fuzzy and lvim-commander read it from there too; deferred, off the startup path
    vim.schedule(function()
        pcall(require("lvim-icons.material").sync)
    end)
    -- image modes: the image-id groups survive veils and :colorscheme; a font change redraws the images
    require("lvim-icons.placeholders").setup()
    svg.setup() -- image modes: recolour the images when the theme changes

    -- `:LvimIcons` opens the gallery; `:LvimIcons mode {nerd|mix|material}` switches the mode live
    vim.api.nvim_create_user_command("LvimIcons", function(o)
        if o.fargs[1] == "mode" then
            if o.fargs[2] then
                M.set_mode(o.fargs[2])
            else
                vim.notify("lvim-icons: mode = " .. svg.mode())
            end
            return
        end
        M.gallery()
    end, {
        nargs = "*",
        desc = "lvim-icons: open the icon gallery, or `mode <nerd|mix|material>` to switch the mode",
        complete = function(_, line)
            if line:match("^%S+%s+mode%s+%S*$") then
                return { "nerd", "mix", "material" }
            end
            if line:match("^%S+%s+%S*$") then
                return { "mode" }
            end
            return {}
        end,
    })
end

return M
