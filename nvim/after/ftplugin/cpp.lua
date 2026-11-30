-- C++ indenting like clang-format's default (and most C++ code): nvim's own C++ indent
-- pushed everything inside `namespace x {` one level right and indented `public:` /
-- `private:` like code, so re-indenting (=) moved almost every line of normal C++.
--   N-s  nothing extra inside namespace { }      g0  public: / private: at the class's level
--   E-s  nothing extra inside extern "C" { }
vim.opt_local.cinoptions:append({ 'N-s', 'g0', 'E-s' })
vim.b.undo_ftplugin = (vim.b.undo_ftplugin or '') .. ' | setl cino<'
