-- LaTeX like Overleaf: code on the left, compiled PDF on the right.
--
--   Space l l   compile + PDF in a terminal pane on the right (tdf, in Ghostty or iTerm).
--               From then on every :w recompiles and the PDF reloads.
--               In the PDF pane: j/k or arrows = pages, / = search, i = dark mode,
--               q = close it (nvim goes back to full width). Space l q also closes it.
--               Move between panes: Cmd+[ / Cmd+]  (or Cmd+Opt+arrows)
--   Space l s   same, but in the Skim app instead (sharper, and synced: the PDF follows
--               your cursor, Cmd+Shift+click in it jumps nvim to that line).
--               Space l q closes Skim's PDF and gives the terminal its full size back.
--   Space l v   (Skim) scroll the PDF to where your cursor is
--   Space l e   list of errors / warnings          Space l o   full compiler output
--   Space l t   table of contents (jump to section) Space l c   delete .aux/.log/... files
--
-- nvim's own :terminal can't draw images, which is why the PDF pane is a split of the
-- terminal app (Ghostty / iTerm, see pdfpane.lua) and not a panel like Space c c.
-- In any other terminal Space l l uses Skim too.
-- Compiler: tectonic (brew). It downloads any \usepackage it doesn't have on first
-- use (first compile of a new document is slow), like Overleaf. Engine is XeTeX, so
-- \usepackage[utf8]{inputenc} etc. are harmless no-ops.
-- Skim settings already done via `defaults write`: auto-reload on change, and
-- Sync -> Custom: /opt/homebrew/bin/nvim --headless -c "VimtexInverseSearch %line '%file'"

-- tectonic/tdf live in Homebrew; make sure nvim finds them even when not started from a shell
if require('adameljaa.platform').mac and not vim.env.PATH:find('/opt/homebrew/bin', 1, true) then vim.env.PATH = '/opt/homebrew/bin:' .. vim.env.PATH end

vim.g.tex_flavor = 'latex'                  -- .tex is LaTeX, not plain TeX
-- tectonic is optional (README): only ask vimtex for it when it's installed, otherwise
-- vimtex uses latexmk. (Setting it anyway made :checkhealth vimtex show an error.)
if vim.fn.executable('tectonic') == 1 then vim.g.vimtex_compiler_method = 'tectonic' end
-- vimtex's own viewer hook would launch Skim after every build, even when you use the
-- terminal pane, so the viewers are driven from this file instead.
vim.g.vimtex_view_enabled = 0
vim.g.vimtex_quickfix_mode = 2              -- on errors: show the list, don't jump into it
vim.g.vimtex_quickfix_open_on_warning = 0   -- warnings alone (overfull hbox...) don't pop it up

local live = false        -- set by Space l l / s: recompile on every save
local viewer = 'term'     -- 'term' (tdf in a terminal split) or 'skim'
local pending_pdf = nil   -- PDF to show once the first compile succeeds
local queued = false      -- saved again while compiling: run once more afterwards
local build = nil         -- { pdf, log, start, tex, line } of the compile in progress
local skim_used = false   -- a PDF went to Skim (Space l s, or no split possible)

-- The tdf pane, and putting Skim beside the terminal window: pdfpane.lua.
-- Not a Mac: no Ghostty / iTerm / Skim, so every view (Space l l, l s, l v) goes to an
-- ordinary PDF app via pdfpane.open_external (zathura if installed: follows your
-- cursor, and Ctrl+click in it jumps nvim to that line).
local pdfpane = require('adameljaa.pdfpane')
local platform = require('adameljaa.platform')

local function osa(lang, script, args, cb)
  local cmd = { 'osascript', '-l', lang, '-e', script }
  vim.list_extend(cmd, args or {})
  if cb then return vim.system(cmd, { text = true }, vim.schedule_wrap(cb)) end
  return vim.trim(vim.system(cmd, { text = true }):wait().stdout or '')
end

---------------------------------------------------------------- Skim
-- Open (or reload) `pdf` in Skim and scroll it to `line` of `tex`, without stealing focus.
local function skim_js(pdf, tex, line)
  return ([[
var app = Application("Skim"); var f = Path(%q);
try { var d = app.documents.whose({ file: { _equals: f } }); if (d.length > 0) app.revert(d) } catch (e) {}
app.open(f);
app.documents[0].go({ to: app.texLines[%d], from: Path(%q), showingReadingBar: true });
]]):format(pdf, math.max(line - 1, 0), tex)
end

local function show_skim(pdf, tex, line, first)
  skim_used = true
  osa('JavaScript', skim_js(pdf, tex, line), nil, function() end)
  if first then pdfpane.tile(pdf) end   -- side by side, so it's not hidden behind the terminal
end

---------------------------------------------------------------- common
local function pdf_path() return vim.b.vimtex.root .. '/' .. vim.b.vimtex.name .. '.pdf' end

local function show(pdf, tex, line, first)
  if not platform.mac then return pdfpane.open_external(pdf, tex, line) end
  if viewer == 'skim' or not pdfpane.can_split() then show_skim(pdf, tex, line, first)
  else pdfpane.open(pdf) end
end

local function close_viewer()
  if not platform.mac then
    if not pdfpane.close_external() then vim.notify('No PDF view open') end
    live, pending_pdf = false, nil
    return
  end
  local closed = pdfpane.close()
  if skim_used then
    pdfpane.untile(vim.b.vimtex and pdf_path() or '')   -- closes the PDF in Skim too
    skim_used, closed = false, true
  end
  live, pending_pdf = false, nil
  if not closed then vim.notify('No PDF view open') end
end

-- :VimtexCompile toggles (a second call stops a running compile), so a quick
-- second :w would cancel the build. Instead queue it and rebuild when this one ends.
local function compile()
  if vim.fn.eval('b:vimtex.compiler.is_running()') == 1 then queued = true return end
  local pdf = pdf_path()
  build = { pdf = pdf, log = (pdf:gsub('%.pdf$', '.log')), start = os.time(),
            tex = vim.api.nvim_buf_get_name(0), line = vim.fn.line('.') }
  vim.cmd('VimtexCompile')
end

-- First real error in the .log, as "line 47: Unable to load picture ... 'energy_plot.jpg'."
local function first_log_error(log)
  local ok, lines = pcall(vim.fn.readfile, log)
  if not ok then return nil end
  for i, l in ipairs(lines) do
    if l:match('^! ') then
      local msg = l:sub(3)
      for j = i + 1, math.min(i + 12, #lines) do
        local n = lines[j]:match('^l%.(%d+)')
        if n then return 'line ' .. n .. ': ' .. msg end
      end
      return msg
    end
  end
end

local function open_preview(mode)
  return function()
    if not vim.b.vimtex then
      vim.notify('Not a LaTeX file (or vimtex not loaded)', vim.log.levels.WARN)
      return
    end
    if vim.fn.executable('tectonic') == 0 and vim.fn.executable('latexmk') == 0 then
      vim.notify('No LaTeX compiler installed: install tectonic (see the dotfiles README)', vim.log.levels.WARN)
      return
    end
    if mode ~= viewer then close_viewer() end    -- switching tdf <-> Skim
    viewer, live = mode, true
    local pdf = pdf_path()
    if vim.fn.filereadable(pdf) == 1 then
      show(pdf, vim.api.nvim_buf_get_name(0), vim.fn.line('.'), true)   -- old PDF now, refreshed after the build
    else
      pending_pdf = pdf                                                -- nothing yet: show after the build
    end
    vim.notify('Compiling ' .. vim.b.vimtex.name .. '.tex (new packages download on first use, can take a minute)…')
    if vim.bo.modified then vim.cmd('silent write') else compile() end   -- :w compiles via BufWritePost
  end
end

local grp = vim.api.nvim_create_augroup('latex_overleaf', { clear = true })

vim.api.nvim_create_autocmd('BufWritePost', {
  group = grp, pattern = '*.tex',
  callback = function() if live and vim.b.vimtex then compile() end end,
})

-- These fire in whatever buffer is current when the build ends, so no vim.b here.
local function after_build(ok)
  local b = build
  build = nil
  -- vimtex decides "success" by parsing the log, and its parser misses some errors
  -- (e.g. a missing image). The real test: did this build write a new PDF?
  if b and vim.fn.getftime(b.pdf) < b.start then ok = false end
  if queued then
    queued = false
    vim.schedule(function() if vim.b.vimtex then compile() end end)
  end
  if ok and b and live then
    local first = pending_pdf ~= nil
    pending_pdf = nil
    -- terminal pane reloads by itself; Skim gets reloaded + scrolled to where you were typing
    if first or viewer == 'skim' or not pdfpane.can_split() then show(b.pdf, b.tex, b.line, first) end
  end
  if not ok then
    local err = b and first_log_error(b.log)
    vim.notify('LaTeX build failed' .. (err and (':\n' .. err) or '') ..
      '\n(Space l e = error list, Space l o = full output)', vim.log.levels.ERROR)
  end
end
vim.api.nvim_create_autocmd('User', { group = grp, pattern = 'VimtexEventCompileSuccess', callback = function() after_build(true) end })
vim.api.nvim_create_autocmd('User', { group = grp, pattern = 'VimtexEventCompileFailed', callback = function() after_build(false) end })


vim.api.nvim_create_autocmd('FileType', {
  group = grp, pattern = 'tex',
  callback = function(ev)
    local function map(lhs, rhs, desc) vim.keymap.set('n', lhs, rhs, { buffer = ev.buf, desc = desc }) end
    map('<leader>ll', open_preview('term'), 'LaTeX: compile + PDF pane on the right')
    map('<leader>ls', open_preview('skim'), 'LaTeX: compile + PDF in Skim (synced)')
    map('<leader>lq', close_viewer, 'LaTeX: close the PDF view')
    map('<leader>lv', function()
      if not platform.mac then pdfpane.open_external(pdf_path(), vim.api.nvim_buf_get_name(0), vim.fn.line('.'))
      elseif viewer == 'skim' then show_skim(pdf_path(), vim.api.nvim_buf_get_name(0), vim.fn.line('.'), false)
      else vim.notify('Cursor sync needs Skim: Space l s') end
    end, 'LaTeX: show cursor position in PDF (Skim)')
    map('<leader>le', '<cmd>VimtexErrors<CR>', 'LaTeX: errors / warnings')
    map('<leader>lo', '<cmd>VimtexCompileOutput<CR>', 'LaTeX: compiler output')
    map('<leader>lt', '<cmd>VimtexTocToggle<CR>', 'LaTeX: table of contents')
    map('<leader>lc', '<cmd>VimtexClean<CR>', 'LaTeX: delete aux files')
    vim.wo.wrap, vim.wo.linebreak = true, true   -- prose: wrap long lines at word boundaries
  end,
})
