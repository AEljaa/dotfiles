-- Indenting for SystemVerilog (.sv) and Verilog (.v), used by after/indent/*.lua.
--
-- Replaces nvim's built-in indenter for these (indent/systemverilog.vim, from 2017),
-- which got lost after a `typedef enum ... { ... } state_t;` (the closing `}` line looked
-- like an unfinished statement): every line after it, always_ff / always_comb and all,
-- came out one level too far right. It also didn't indent generate / property bodies
-- while typing.
--
-- How it works: each line's indent comes from the line of code above it:
--   * that line opened something   -> one level more   (begin, case, fork, {, (,
--     module / function / task / generate / property / class / ... at the start)
--   * this line closes something   -> one level less   (end, endcase, join, }, ), end...)
--   * a one-statement body          -> one level more, and back after it
--                                      (if / else / for / always ... without begin,
--                                       and case labels like `IDLE:`)
--   * `begin` on its own line       -> lines up with its if / always / else
--   * a statement continued on the next line -> one level more, but a line you've
--     aligned further yourself (e.g. under a `?`) is left where it is
--   * `ifdef / `else / `endif lines -> left where you put them
-- Comments and strings are ignored. Module headers (#( parameters ) ( ports );) are
-- handled by header_indent() in after/indent/systemverilog.lua.

local M = {}

local OPEN_ANYWHERE = { begin = true, fork = true, case = true, casex = true, casez = true,
  randcase = true, randsequence = true }
local OPEN_AT_START = { module = true, macromodule = true, interface = true, program = true,
  package = true, class = true, ['function'] = true, task = true, property = true,
  sequence = true, covergroup = true, checker = true, clocking = true, generate = true,
  specify = true, primitive = true, table = true, config = true }
local QUALIFIER = { static = true, automatic = true, virtual = true, ['local'] = true,
  protected = true, default = true, global = true }
local NOT_A_BLOCK = { extern = true, import = true, export = true, pure = true, typedef = true }
local CLOSE = { ['end'] = true, endcase = true, join = true, join_any = true, join_none = true,
  endmodule = true, endinterface = true, endprogram = true, endpackage = true, endclass = true,
  endfunction = true, endtask = true, endproperty = true, endsequence = true, endgroup = true,
  endchecker = true, endclocking = true, endgenerate = true, endspecify = true,
  endprimitive = true, endtable = true, endconfig = true }
local CONTROL = { ['if'] = true, ['else'] = true, ['for'] = true, foreach = true, ['while'] = true,
  ['repeat'] = true, forever = true, always = true, always_ff = true, always_comb = true,
  always_latch = true, initial = true, final = true, ['do'] = true }

-- The code on a line, without comments and strings (same columns).
local function code_of(line)
  local s = line:gsub('//.*$', ''):gsub('/%*.-%*/', function(c) return (' '):rep(#c) end)
  s = s:gsub('"[^"]*"', function(c) return (' '):rep(#c) end)
  return s
end

-- What a line does: { code, first, last_word, net, leading_close, dangling, label,
-- starts_begin, preproc, blank }
local function analyze(line)
  local code = code_of(line)
  local t = vim.trim(code)
  local a = { code = t, net = 0, blank = t == '' or t:match('^%*') ~= nil or t:match('^/%*') ~= nil }
  if a.blank then return a end
  if t:sub(1, 1) == '`' then a.preproc = true return a end
  local tokens = {}
  for tok in t:gmatch('[%w_$]+') do tokens[#tokens + 1] = tok end
  a.first = t:match('^[%w_$]+') or t:sub(1, 1)
  a.last_word = t:match('([%w_$]+)%s*$')
  -- keyword blocks only count at the start of a line (after qualifiers like automatic),
  -- and not for prototypes (extern / import "DPI" / pure virtual / typedef class)
  local i = 1
  while tokens[i] and QUALIFIER[tokens[i]] do i = i + 1 end
  local start_kw = tokens[i]
  local prototype = NOT_A_BLOCK[tokens[1]] ~= nil
  -- count opens / closes in order, so a leading closer can be set apart. Blocks (begin,
  -- case, module...) and brackets ({ ( ) }) are counted separately.
  local block, brackets, first_counted = 0, 0, nil
  for pos, tok in t:gmatch('()([%w_$]+)') do
    local d = 0
    if OPEN_ANYWHERE[tok] then d = 1
    elseif CLOSE[tok] then d = -1
    elseif OPEN_AT_START[tok] and tok == start_kw and not prototype then d = 1 end
    if d ~= 0 then block = block + d; if not first_counted then first_counted = { pos = pos, d = d, kind = 'block' } end end
  end
  for pos, ch in t:gmatch('()([{}()])') do
    local d = (ch == '{' or ch == '(') and 1 or -1
    brackets = brackets + d
    if not first_counted or pos < first_counted.pos then first_counted = { pos = pos, d = d, kind = 'bracket' } end
  end
  a.raw_brackets = brackets                     -- all of them, for finding where a ( opened
  a.raw_block = block
  a.leading_close = first_counted ~= nil and first_counted.pos == 1 and first_counted.d < 0
  -- the line's own leading closer already moved this line left: don't count it again
  if a.leading_close then
    a.leading_kind = first_counted.kind
    if first_counted.kind == 'block' then block = block + 1 else brackets = brackets + 1 end
  end
  a.block, a.brackets = block, brackets
  a.net = block + brackets
  a.starts_begin = a.first == 'begin'
  a.ends_begin = a.last_word == 'begin' or t:match('begin%s*:%s*[%w_$]+$') ~= nil
  local first_word = a.first
  if a.leading_close and (tokens[2] == 'else') then first_word = 'else' end
  local parens = select(2, t:gsub('%(', '')) - select(2, t:gsub('%)', ''))
  a.dangling = CONTROL[first_word] ~= nil and not t:match(';%s*$') and not a.ends_begin and parens == 0
  a.label = not a.dangling and t:match('[^:]:%s*$') ~= nil and not t:match('::%s*$')
  a.ends_stmt = t:match('[;,]%s*$') ~= nil
  return a
end

local START = { module = 1, interface = 1, program = 1, package = 1, class = 1, macromodule = 1 }

-- Module / interface / package / class headers: indent for line `lnum`, or nil when
-- it isn't in a header or the first line after one. (The built-in indenter pushed
-- `) (`, `);` and the whole body 8 spaces too far right.)
local function header_indent(lnum)
  local sw = vim.fn.shiftwidth()
  -- nearest module/... start above, unless its end came first
  local m
  for l = lnum - 1, math.max(1, lnum - 300), -1 do   -- headers are near the top of a module
    local t = vim.fn.getline(l)
    local kw = t:match('^%s*(%l+)')
    if kw and kw:match('^end') and START[kw:sub(4)] then return nil end   -- after an endmodule
    if kw and START[kw] and not t:match('^%s*%l+%s*;') then m = l; break end
    if kw == 'virtual' and t:match('^%s*virtual%s+class') then m = l; break end
  end
  if not m then return nil end
  local base = vim.fn.indent(m)

  local cur = vim.fn.getline(lnum)
  local kw = cur:match('^%s*(%l+)')
  if kw and kw:match('^end') and START[kw:sub(4)] then return base end   -- endmodule

  -- Where does the header end? (`;` with all brackets closed)
  local depth, hdr_end = 0, nil
  for l = m, lnum - 1 do
    local t = vim.fn.getline(l):gsub('//.*$', '')
    for ch in t:gmatch('[%(%);]') do
      if ch == '(' then depth = depth + 1
      elseif ch == ')' then depth = depth - 1
      elseif depth <= 0 then hdr_end = l; break end
    end
    if hdr_end then break end
  end

  if not hdr_end then                                  -- still inside the header
    if cur:match('^%s*%)') then return base end        -- `) (` and `);` line up with module
    return base + sw                                   -- parameters / ports
  end
  local prev = vim.fn.prevnonblank(lnum - 1)
  if prev == hdr_end then return base + sw end         -- first line of the body
  return nil
end

local function prev_code(lnum)
  local l = lnum - 1
  while l >= 1 do
    local a = analyze(vim.fn.getline(l))
    if not a.blank and not a.preproc then return l, a end
    l = l - 1
  end
end

-- a line that continues on the next one: a statement split after an operator
-- (`x = a &&`, `y <=`, `c ? a :`...). Only operators count: a list item without a comma
-- (the last enum value, the last port) is not a continuation.
local function continues(a)
  if a.blank or a.preproc or a.ends_stmt or a.dangling or a.ends_begin then return false end
  return a.code:match('[=+%-%*/%%&|%^~<>%?]%s*$') ~= nil
end
-- a line that starts with an operator continues the statement above (`? a`, `: b`, `&& c`)
local function starts_with_operator(a)
  return a.code ~= nil and (a.code:match('^[%?:&|%+%-%*/%^]') ~= nil) and not a.code:match('^::')
end

-- where the statement that `lnum` belongs to starts
local function stmt_start(lnum)
  local s = lnum
  for _ = 1, 30 do
    local q, qa = prev_code(s)
    if not q or not (continues(qa) or starts_with_operator(analyze(vim.fn.getline(s)))) then break end
    s = q
  end
  return s
end

-- the line where the brackets that line `p` closes (but didn't open) were opened
local function open_line(p, need)
  local q = p
  for _ = 1, 300 do
    q = q - 1
    if q < 1 then return nil end
    local qa = analyze(vim.fn.getline(q))
    if not qa.blank and not qa.preproc then
      need = need - (qa.raw_brackets or 0)
      if need <= 0 then return q end
    end
  end
end

-- the line that opened the block line `p` starts by closing (`endcase` -> its `case`)
local function block_open_line(p)
  local need, q = 1, p
  for _ = 1, 2000 do
    q = q - 1
    if q < 1 then return nil end
    local qa = analyze(vim.fn.getline(q))
    if not qa.blank and not qa.preproc then
      need = need - (qa.raw_block or 0)
      if need <= 0 then return q end
    end
  end
end

function M.indent(lnum)
  local sw = vim.fn.shiftwidth()
  local cur = analyze(vim.fn.getline(lnum))
  if cur.preproc then return -1 end                    -- `ifdef etc: as you typed it
  local p, pa = prev_code(lnum)
  if not p then return 0 end
  local ind

  local pp, ppa = prev_code(p)
  if pa.dangling or pa.label then
    -- body of `if (x)` / `always_ff @(..)` / `IDLE:`; a `begin` lines up with the header
    ind = vim.fn.indent(p) + ((cur.starts_begin) and 0 or sw)
  elseif ppa and (ppa.dangling or ppa.label) and not pa.starts_begin and pa.net == 0
      and pa.ends_stmt then
    -- the line after a one-statement body: back to the header's level
    ind = vim.fn.indent(pp)
  elseif pa.ends_stmt and stmt_start(p) ~= p then
    -- after a statement split over several lines: back to where it started
    ind = vim.fn.indent(stmt_start(p))
  elseif pa.brackets < 0 and open_line(p, -pa.brackets) then
    -- the line above closed brackets opened further up (end of a multi-line call /
    -- instance / concatenation): back to the line that opened them
    ind = vim.fn.indent(open_line(p, -pa.brackets)) + sw * math.min(pa.block, 1)
  else
    -- inside brackets the line above opened: keep it if you've lined it up yourself
    -- (e.g. arguments under the opening bracket)
    if pa.brackets > 0 and vim.fn.indent(lnum) > vim.fn.indent(p) and vim.fn.getline(lnum):match('%S') then
      return -1
    end
    ind = vim.fn.indent(p) + sw * math.min(pa.net, 1)
    if continues(pa) or (starts_with_operator(cur) and not pa.ends_stmt and not pa.dangling
        and not pa.label and pa.net == 0 and not pa.ends_begin) then
      -- this line continues the statement above: one level more, unless you've
      -- already lined it up further yourself
      local mine = vim.fn.indent(lnum)
      if mine > vim.fn.indent(p) and vim.fn.getline(lnum):match('%S') then return -1 end
      ind = vim.fn.indent(p) + sw
    end
  end
  -- the line above closed a block (endcase / join / end) that was itself the one-statement
  -- body of an `IDLE:` label or an if / else without begin: back to that header's level
  if pa.leading_close and pa.leading_kind == 'block' and pa.block <= 0 then
    local q = block_open_line(p)
    if q then
      local qq, qqa = prev_code(q)
      if qqa and (qqa.dangling or qqa.label) and not analyze(vim.fn.getline(q)).starts_begin then
        ind = vim.fn.indent(qq)
      end
    end
  end
  if cur.leading_close then ind = ind - sw end
  return math.max(ind, 0)
end

-- for 'indentexpr': headers first, then the block structure; if anything goes wrong,
-- leave the line's indent as it is (-1) rather than throw an error while you type
function M.indentexpr()
  local lnum = vim.v.lnum
  local ok, n = pcall(header_indent, lnum)
  if ok and n then return n end
  local ok2, m = pcall(M.indent, lnum)
  if ok2 and m then return m end
  return -1
end

-- set up a buffer (called from after/indent/systemverilog.lua and verilog.lua)
function M.setup()
  vim.bo.indentexpr = "v:lua.require'adameljaa.svindent'.indentexpr()"
  -- re-indent as soon as you type these at the start of a line (on top of the built-in
  -- list: end, endcase, endmodule, join...)
  vim.opt_local.indentkeys:append({ '0)', '0}', '=else', '=begin', '=endgenerate', '=endcase',
    '=endfunction', '=endtask', '=endproperty', '=endsequence', '=endclass', '=endpackage',
    '=endinterface', '=endprogram', '=endgroup', '=endclocking', '=endchecker', '=join',
    '=join_any', '=join_none', '=end',
    -- a line starting with an operator continues the one above (`? a`, `: b`, `&& c`)
    '0?', '0:', '0&', '0|' })
  vim.b.undo_indent = (vim.b.undo_indent or '') .. ' | setl inde< indk<'
end

return M
