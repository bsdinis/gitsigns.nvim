local helpers = require('test.gs_helpers')

local clear = helpers.clear
local eq = helpers.eq
local eq_path = helpers.eq_path
local exec_lua = helpers.exec_lua
local fn = helpers.fn
local mkdir = helpers.mkdir
local write_to_file = helpers.write_to_file
local uv = vim.uv or vim.loop ---@diagnostic disable-line: deprecated
local tmpdir --- @type string

helpers.env()

-- Join path segments with '/' and normalize.
--- @param ... string
--- @return string
local function join(...)
  return (vim.fs.normalize(table.concat({ ... }, '/')))
end

-- Need to use tmpdir instead of scratch to avoid confusion with the actual git
-- repo present. This allows us to test the jj path.
local function refresh_paths()
  tmpdir = join(uv.os_tmpdir() or '/tmp', 'jj-bin-test-' .. tostring(uv.hrtime()))
  mkdir(tmpdir)
  -- On Windows, os_tmpdir() can return a short (8.3) path alias (e.g.
  -- `RUNNER~1` on GitHub Actions runners) that doesn't string-match the
  -- long-form paths git and the OS report elsewhere. Canonicalize once here
  -- so every path built from `tmpdir` agrees with what git returns.
  tmpdir = join(uv.fs_realpath(tmpdir) or tmpdir)
end

local function cleanup_tmpdir()
  if tmpdir then
    fn.delete(tmpdir, 'rf')
  end
end

--- @param cmd string[]
--- @param errmsg string
local function system_ok(cmd, errmsg)
  local output = fn.system(cmd)
  eq(0, exec_lua('return vim.v.shell_error'), ('%s\n%s'):format(errmsg, output))
end

--- @param path string
local function jj_in(path, ...)
  -- For git init (which creates a new repo), pass the path as a destination arg
  -- For other commands, use --repository to operate on an existing repo
  local args = { ... }
  if args[1] == 'git' and args[2] == 'init' then
    -- jj git init <destination> [options]
    system_ok(
      { 'jj', 'git', 'init', '--no-colocate', path },
      ('jj git init failed in %s'):format(path)
    )
  else
    system_ok(
      vim.list_extend({ 'jj', '--repository', path }, args),
      ('jj command failed in %s'):format(path)
    )
  end
end

--- @param path string
local function git_in(path, ...)
  system_ok(
    vim.list_extend({ 'git', '-C', path }, { ... }),
    ('git command failed in %s'):format(path)
  )
end

describe('jj (real binary)', function()
  local has_jj --- @type boolean

  before_each(function()
    clear()
    refresh_paths()
    helpers.setup_path()
    has_jj = fn.executable('jj') == 1
  end)

  after_each(function()
    cleanup_tmpdir()
  end)

  it('resolves gitdir for an uncolocated jj repo', function()
    if not has_jj then
      return
    end

    local workspace = join(tmpdir, 'uncolocated')
    mkdir(workspace)

    -- Create an uncolocated jj repo via real jj binary
    jj_in(workspace, 'git', 'init')

    local result = exec_lua(function(dir)
      local async = require('gitsigns.async')
      local Repo = require('gitsigns.git.repo')

      -- Discover from workspace directory
      local info = async.run(Repo.get_info, dir):wait(5000)
      return info
    end, workspace)

    assert(result, 'get_info should succeed for uncolocated jj repo')
    -- Verify gitdir is valid and actually points to a git directory
    local gitdir = result.gitdir
    assert(gitdir, 'gitdir should be non-nil')
    local git_valid = fn.system({ 'git', '--git-dir', gitdir, 'rev-parse', '--git-dir' })
    eq(
      0,
      exec_lua('return vim.v.shell_error'),
      ('gitdir %s is not a valid git directory'):format(gitdir)
    )
    eq_path(workspace, result.toplevel)
    eq(true, result.detached)
    eq(nil, result.abbrev_head)
  end)

  it('resolves a secondary jj workspace to its own toplevel', function()
    if not has_jj then
      return
    end

    local primary = join(tmpdir, 'ws-primary')
    local secondary = join(tmpdir, 'ws-secondary')
    mkdir(primary)

    -- Create primary workspace via real jj binary
    jj_in(primary, 'git', 'init')

    -- Create secondary workspace via real jj binary
    jj_in(primary, 'workspace', 'add', secondary)

    -- Resolve both workspaces and verify they return the same gitdir
    local result_primary = exec_lua(function(dir)
      local async = require('gitsigns.async')
      local Repo = require('gitsigns.git.repo')

      local info = async.run(Repo.get_info, dir):wait(5000)
      return info
    end, primary)

    local result_secondary = exec_lua(function(dir)
      local async = require('gitsigns.async')
      local Repo = require('gitsigns.git.repo')

      local info = async.run(Repo.get_info, dir):wait(5000)
      return info
    end, secondary)

    assert(result_primary, 'get_info should succeed for primary workspace')
    assert(result_secondary, 'get_info should succeed for secondary workspace')

    -- Secondary workspace should resolve to its own toplevel, not primary
    eq_path(secondary, result_secondary.toplevel)
    eq_path(primary, result_primary.toplevel)

    -- Both should resolve to the same gitdir (they share a backing store)
    eq_path(result_primary.gitdir, result_secondary.gitdir)

    -- Verify the gitdir is valid
    local gitdir = result_secondary.gitdir
    assert(gitdir, 'gitdir should be non-nil')
    local git_valid = fn.system({ 'git', '--git-dir', gitdir, 'rev-parse', '--git-dir' })
    eq(
      0,
      exec_lua('return vim.v.shell_error'),
      ('gitdir %s is not a valid git directory'):format(gitdir)
    )

    eq(true, result_secondary.detached)
    eq(nil, result_secondary.abbrev_head)
  end)
end)
