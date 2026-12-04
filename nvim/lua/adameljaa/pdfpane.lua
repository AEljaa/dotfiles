-- A PDF shown in a split pane on the right of this nvim (tdf, reloads by itself when
-- the file changes), in Ghostty or iTerm. Used by markdown.lua and latex.lua. Inside
-- tmux it splits the terminal window you're typing in (tmux just gets narrower). In any
-- other terminal it uses Skim, put beside the terminal window.
-- Not on a Mac (Linux / WSL / Windows): an ordinary PDF app instead, see open_external.
local M = {}
local platform = require('adameljaa.platform')

local pane = nil       -- { app = 'ghostty' | 'iterm', id = ... }: the split showing `shown`
local opening = false  -- a split is being made (it answers asynchronously)
local shown = nil      -- PDF in the pane, or in Skim when there's no pane
local in_skim = false  -- M.open put `shown` in Skim
local saved = nil      -- terminal window size before Skim was put beside it (JSON)

local function osa(lang, script, args, cb)
  local cmd = vim.list_extend({ 'osascript', '-l', lang, '-e', script }, args or {})
  if cb then return vim.system(cmd, { text = true }, vim.schedule_wrap(cb)) end
  return vim.trim(vim.system(cmd, { text = true }):wait().stdout or '')
end

local function run(cmd)
  local ok, r = pcall(function() return vim.system(cmd, { text = true }):wait(3000) end)
  return (ok and r.code == 0) and vim.trim(r.stdout or '') or ''
end

-- The terminal app you're typing in right now: 'ghostty', 'iterm' or nil (another one).
-- Inside tmux TERM_PROGRAM is "tmux" and the other variables belong to whichever terminal
-- started the tmux server, so ask tmux what the attached client is.
function M.terminal()
  if not platform.mac then return nil end
  if vim.env.TMUX then
    local t = run({ 'tmux', 'display-message', '-p', '#{client_termname} #{client_termtype}' }):lower()
    if t:find('ghostty', 1, true) then return 'ghostty' end
    if t:find('iterm', 1, true) then return 'iterm' end
  elseif vim.env.TERM_PROGRAM == 'ghostty' then return 'ghostty'
  elseif vim.env.TERM_PROGRAM == 'iTerm.app' then return 'iterm' end
  if vim.env.ITERM_SESSION_ID or vim.env.LC_TERMINAL == 'iTerm2' then return 'iterm' end
  return nil
end

-- Can the PDF go in a split pane next to nvim? (No: Skim instead.)
function M.can_split() return M.terminal() ~= nil end

---------------------------------------------------------------- the split pane
-- act: exists | close | split. argv 2 = the pane's id (split: the terminal to split),
-- argv 3 = the command to run in the new pane. split prints the new pane's id
-- (Ghostty: "id|tty").
local SCRIPTS = {
  -- Ghostty finds the terminal to split by its tty (see host()). (Not `key` or `ref`: those are
  -- words in AppleScript / Ghostty's dictionary.)
  ghostty = [[
on run argv
  set act to item 1 of argv
  set wanted to item 2 of argv
  tell application "Ghostty"
    repeat with t in terminals
      if act is "split" then
        if (tty of t) is wanted then
          set cfg to new surface configuration
          set command of cfg to (item 3 of argv)
          set wait after command of cfg to false
          set p to split t direction right with configuration cfg
          focus t
          return (id of p) & "|" & (tty of p)
        end if
      else if (id of t) is wanted then
        if act is "close" then close t
        return "yes"
      end if
    end repeat
  end tell
  return ""
end run
]],
  iterm = [[
on run argv
  set act to item 1 of argv
  set sid to item 2 of argv
  tell application "iTerm"
    repeat with w in windows
      repeat with t in tabs of w
        repeat with s in sessions of t
          if unique id of s is sid then
            if act is "exists" then return "yes"
            if act is "close" then
              close s
              return "yes"
            end if
            if act is "split" then
              tell s to set p to (split vertically with default profile command (item 3 of argv))
              tell s to select
              return unique id of p
            end if
          end if
        end repeat
      end repeat
    end repeat
  end tell
  return ""
end run
]],
}

-- The terminal to split: the one this nvim (or, in tmux, the client you're typing in)
-- is drawn in. Ghostty: its tty. iTerm: its session id.
local function host(app)
  if app == 'ghostty' then
    if vim.env.TMUX then return run({ 'tmux', 'display-message', '-p', '#{client_tty}' }) end
    -- nvim's UI process owns the terminal; this (server) process was started by it
    for _, pid in ipairs({ vim.uv.os_getppid(), vim.fn.getpid() }) do
      local t = run({ 'ps', '-o', 'tty=', '-p', tostring(pid) })
      if t ~= '' and not t:find('?', 1, true) then return '/dev/' .. t end
    end
    return ''
  end
  if not vim.env.TMUX and vim.env.ITERM_SESSION_ID then return vim.env.ITERM_SESSION_ID:match(':(.+)$') or '' end
  return osa('AppleScript', 'tell application "iTerm" to get unique id of current session of current window')
end

local NAME = { ghostty = 'Ghostty', iterm = 'iTerm' }

local function failed(app, err)
  err = vim.trim(err or '')
  if err:find('-1743', 1, true) then   -- macOS said no to scripting the terminal
    err = 'macOS blocks nvim from controlling ' .. NAME[app] ..
      ': allow it in System Settings > Privacy & Security > Automation'
  end
  vim.notify('Could not open the PDF pane' .. (err ~= '' and (': ' .. err) or ''), vim.log.levels.ERROR)
end

function M.is_open()
  return pane ~= nil and osa('AppleScript', SCRIPTS[pane.app], { 'exists', pane.id }) == 'yes'
end

local function close_pane()
  if not M.is_open() then pane = nil return false end
  -- Ghostty takes the pane away at once, but tdf can take 10+ s to notice: end it too
  -- (it then exits with an error, so its pane doesn't try to close itself as well)
  local procs = pane.tty and run({ 'ps', '-o', 'pid=,comm=', '-t', (pane.tty:gsub('^/dev/', '')) }) or ''
  osa('AppleScript', SCRIPTS[pane.app], { 'close', pane.id })
  for pid, comm in procs:gmatch('(%d+) +([^\n]+)') do
    if comm:match('tdf$') then vim.uv.kill(tonumber(pid), 'sigterm') end
  end
  pane = nil
  return true
end

-- Ghostty leaves a pane open after its program ends (until you press a key, whatever
-- "wait after command" says), so after tdf quits normally (q) the pane closes itself:
-- it asks Ghostty to close the terminal with its own tty. ($0 = tdf, $1 = the PDF.)
local SELF_CLOSING = [["$0" -f "$1" && exec /usr/bin/osascript -e 'on run a' ]] ..
  [[-e 'tell application "Ghostty"' -e 'repeat with t in terminals' ]] ..
  [[-e 'if (tty of t) is (item 1 of a) then' -e 'close t' -e 'exit repeat' -e 'end if' ]] ..
  [[-e 'end repeat' -e 'end tell' -e 'end run' "$(tty)"]]

local function split(app, pdf)
  local h = host(app)
  if h == '' then return vim.notify('Could not find the ' .. NAME[app] .. ' window to split', vim.log.levels.ERROR) end
  local tdf = vim.fn.exepath('tdf'); if tdf == '' then tdf = '/opt/homebrew/bin/tdf' end
  local q = vim.fn.shellescape
  local cmd = q(tdf) .. ' -f ' .. q(pdf)   -- -f: just the page
  if app == 'ghostty' then cmd = '/bin/sh -c ' .. q(SELF_CLOSING) .. ' ' .. q(tdf) .. ' ' .. q(pdf) end
  opening = true
  osa('AppleScript', SCRIPTS[app], { 'split', h, cmd }, function(r)
    opening = false
    local id, tty = vim.trim(r.stdout or ''):match('^([^|]+)|?(.*)$')
    if id then pane = { app = app, id = id, tty = tty ~= '' and tty or nil } else failed(app, r.stderr) end
  end)
end

---------------------------------------------------------------- Skim beside the terminal
-- Skim's window showing argv[1] goes on the right half of the screen, the terminal
-- window on the left. Prints the terminal's old size so untile() can put it back,
-- 'nopdf' if Skim hasn't opened the file yet, 'noaccess:<error>' if macOS won't let
-- us resize Ghostty (that goes through System Events, which needs Accessibility).
local TILE_JS = [[
ObjC.import('AppKit');
function run(argv) {
  const pdf = argv[0], app = argv[1];
  const v = $.NSScreen.mainScreen.visibleFrame;
  const H = $.NSScreen.screens.objectAtIndex(0).frame.size.height;
  const x = v.origin.x, y = H - (v.origin.y + v.size.height), w = v.size.width, h = v.size.height;
  const left = Math.round(w / 2);
  let found = false;
  for (const win of Application('Skim').windows()) {
    try { if (win.document().name() === pdf) { win.bounds = { x: x + left, y: y, width: w - left, height: h }; found = true; break; } } catch (e) {}
  }
  if (!found) return 'nopdf';
  if (app === 'iterm') {
    const it = Application('iTerm').currentWindow;
    const before = JSON.stringify({ app: app, bounds: it.bounds() });
    it.bounds = { x: x, y: y, width: left, height: h };
    return before;
  }
  try {
    const gw = Application('System Events').processes.byName('Ghostty').windows[0];
    const before = JSON.stringify({ app: app, position: gw.position(), size: gw.size() });
    gw.position = [x, y]; gw.size = [left, h];
    return before;
  } catch (e) {
    Application('Skim').activate();   // can't make room for it: at least show it
    return 'noaccess:' + e.message;
  }
}
]]

local RESTORE_JS = [[
function run(argv) {
  const app = Application('Skim');
  if (argv[0] && app.running()) {
    for (const d of app.documents()) { try { if (d.file().toString() === argv[0]) d.close(); } catch (e) {} }
  }
  if (!argv[1]) return;
  const s = JSON.parse(argv[1]);
  if (s.app === 'iterm') { Application('iTerm').currentWindow.bounds = s.bounds; return; }
  const gw = Application('System Events').processes.byName('Ghostty').windows[0];
  gw.position = s.position; gw.size = s.size;
}
]]

local told_access = false

-- Put Skim's window for `pdf` beside the terminal window. Call after asking Skim to
-- open it (retries while Skim is still opening the file).
function M.tile(pdf, tries)
  local app = M.terminal()
  if not app then return end   -- don't know how to move this terminal's window
  tries = tries or 10
  osa('JavaScript', TILE_JS, { vim.fs.basename(pdf), app }, function(r)
    local out = vim.trim(r.stdout or '')
    if out == 'nopdf' then
      if tries > 0 then vim.defer_fn(function() M.tile(pdf, tries - 1) end, 400) end   -- Skim still opening
    elseif out:find('^noaccess:') then
      if not told_access then
        told_access = true
        vim.notify('Skim is on the right, but Ghostty can\'t be made narrower for it: allow Ghostty in ' ..
          'System Settings > Privacy & Security > Accessibility (then Space l q and open it again).', vim.log.levels.WARN)
      end
    elseif out ~= '' then
      saved = saved or out   -- keep the original size across re-tiles
    end
  end)
end

-- Close `pdf` in Skim (nil/'' = leave Skim alone) and give the terminal window its
-- old size back. Returns true if there was anything to undo.
function M.untile(pdf)
  local had = saved ~= nil
  osa('JavaScript', RESTORE_JS, { pdf or '', saved or '' })
  saved = nil
  return had
end

---------------------------------------------------------------- not a Mac
-- Opened once and left open: zathura (and most PDF apps) reload by themselves when the
-- file changes. zathura also gets the cursor position (`tex`, `line`), like Skim does.
local ext = { job = nil, pdf = nil }

local function ext_running()
  return ext.job ~= nil and vim.fn.jobwait({ ext.job }, 0)[1] == -1
end

function M.close_external()
  local closed = ext_running() or ext.pdf ~= nil
  if ext_running() then vim.fn.jobstop(ext.job) end
  ext.job, ext.pdf = nil, nil
  return closed
end

function M.open_external(pdf, tex, line)
  local zathura = vim.fn.executable('zathura') == 1
  local sync = (zathura and tex and line) and { '--synctex-forward', line .. ':1:' .. tex } or {}
  if ext.pdf == pdf and (ext_running() or not ext.job) then
    -- already showing it: just move zathura to the cursor (talks to the open window)
    if zathura and #sync > 0 and ext_running() then
      vim.system(vim.list_extend({ 'zathura' }, vim.list_extend(sync, { pdf })))
    end
    return
  end
  M.close_external()
  local cmd
  if zathura then
    cmd = vim.list_extend(vim.list_extend({ 'zathura' }, sync), { pdf })
    -- LaTeX: Ctrl+click in zathura jumps nvim to that line (vimtex inverse search)
    if tex then table.insert(cmd, 2, '-x'); table.insert(cmd, 3, [[nvim --headless -c "VimtexInverseSearch %{line} '%{input}'"]]) end
  elseif platform.wsl and vim.fn.executable('wslview') == 1 then
    cmd = { 'wslview', pdf }
  elseif platform.wsl then
    cmd = { 'explorer.exe', vim.trim(vim.fn.system({ 'wslpath', '-w', pdf })) }
  end
  ext.pdf = pdf
  if cmd then
    ext.job = vim.fn.jobstart(cmd, { detach = false })
  else
    vim.ui.open(pdf)   -- whatever the system uses for PDFs (xdg-open / Windows default app)
  end
end

---------------------------------------------------------------- open / close
function M.open(pdf)
  if not platform.mac then return M.open_external(pdf) end
  if opening then return end                           -- the pane is on its way
  local app = M.terminal()
  if not app then
    local first = shown ~= pdf
    vim.system({ 'open', '-g', '-a', 'Skim', pdf })   -- -g: keep focus in the terminal
    shown, in_skim = pdf, true
    if first then M.tile(pdf) end
    return
  end
  if M.is_open() then
    if shown == pdf and pane.app == app then return end   -- tdf reloads by itself
    close_pane()                                          -- a different file: swap it
  end
  shown = pdf
  split(app, pdf)
end

-- Returns true if something was closed.
function M.close()
  if not platform.mac then return M.close_external() end
  local closed = close_pane()
  if in_skim then M.untile(shown); closed = true end
  shown, in_skim = nil, false
  return closed
end

return M
