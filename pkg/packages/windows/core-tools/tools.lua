return {
    {
        name = "shell_exec",
        description = "Execute a shell command in the current working directory and return its exit_code and combined stdout/stderr.",
        runtime = "luajit",
        entry = "scripts/core_tools.lua",
        parameters = {
            type = "object",
            properties = {
                command = { type = "string", description = "Shell command to execute" }
            },
            required = { "command" }
        }
    },
    {
        name = "read_file",
        description = "Read a file in chunks by line range (start_line/end_line) or byte_offset, returning metadata (total lines/bytes, eof) and content.",
        runtime = "luajit",
        entry = "scripts/core_tools.lua",
        parameters = {
            type = "object",
            properties = {
                path        = { type = "string",  description = "Path to the file to read" },
                start_line  = { type = "integer", description = "1-based start line (default: 1)" },
                end_line    = { type = "integer", description = "1-based inclusive end line" },
                byte_offset = { type = "integer", description = "0-based byte offset (overrides line mode)" },
                max_bytes   = { type = "integer", description = "Maximum bytes to return in this chunk (default: 12000)" }
            },
            required = { "path" }
        }
    },
    {
        name = "write_file",
        description = "Create or overwrite a file with the specified content.",
        runtime = "luajit",
        entry = "scripts/core_tools.lua",
        parameters = {
            type = "object",
            properties = {
                path    = { type = "string", description = "Destination file path" },
                content = { type = "string", description = "Full text content to write" }
            },
            required = { "path", "content" }
        }
    },
    {
        name = "edit_file",
        description = "Surgically edit an existing file by replacing exact target text with replacement text (single edit or edits array).",
        runtime = "luajit",
        entry = "scripts/core_tools.lua",
        parameters = {
            type = "object",
            properties = {
                path        = { type = "string",  description = "Path to existing file to modify" },
                target      = { type = "string",  description = "Exact text to replace (must match uniquely unless replace_all=true)" },
                replacement = { type = "string",  description = "Replacement text (empty string deletes target)" },
                replace_all = { type = "boolean", description = "Replace every occurrence of target (default: false)" },
                edits       = {
                    type = "array",
                    description = "Optional list of {target, replacement} pairs to apply atomically",
                    items = {
                        type = "object",
                        properties = {
                            target      = { type = "string" },
                            replacement = { type = "string" }
                        },
                        required = { "target", "replacement" }
                    }
                }
            },
            required = { "path" }
        }
    },
    {
        name = "list_dir",
        description = "List files and subdirectories inside a directory.",
        runtime = "luajit",
        entry = "scripts/core_tools.lua",
        parameters = {
            type = "object",
            properties = {
                path = { type = "string", description = "Directory path (defaults to current directory)" }
            }
        }
    },
    {
        name = "glob",
        description = "Find files matching a glob pattern (e.g. '*.lua', 'src/**/*.c') recursively.",
        runtime = "luajit",
        entry = "scripts/core_tools.lua",
        parameters = {
            type = "object",
            properties = {
                pattern        = { type = "string",  description = "Glob pattern (*, ?, **)" },
                path           = { type = "string",  description = "Base directory (default: '.')" },
                max_results    = { type = "integer", description = "Max matches to return (default: 200)" },
                include_hidden = { type = "boolean", description = "Include .git/build/node_modules and dotfiles (default: false)" }
            },
            required = { "pattern" }
        }
    },
    {
        name = "grep",
        description = "Search file contents for a substring or Lua pattern, returning path:line: text matches.",
        runtime = "luajit",
        entry = "scripts/core_tools.lua",
        parameters = {
            type = "object",
            properties = {
                pattern          = { type = "string",  description = "Text or pattern to search for" },
                path             = { type = "string",  description = "File or directory to search (default: '.')" },
                glob             = { type = "string",  description = "Optional filename glob filter (e.g. '*.lua')" },
                case_insensitive = { type = "boolean", description = "Case-insensitive search (default: false)" },
                regex            = { type = "boolean", description = "Treat pattern as Lua pattern instead of literal string (default: false)" },
                context_lines    = { type = "integer", description = "Context lines before/after each match (default: 0)" },
                max_results      = { type = "integer", description = "Max matching lines to return (default: 100)" }
            },
            required = { "pattern" }
        }
    },
  {
    name = "lua_eval",
    runtime = "luajit",
    entry = "scripts/core_tools.lua",
    description = "Evaluate Lua / LuaJIT code directly inside the ss runtime and return printed output and return values. Use this instead of shelling out to lua, luajit, or ss chat.",
    parameters = {
      type = "object",
      properties = {
        code = {
          type = "string",
          description = "Lua or LuaJIT source code to execute (e.g. 'return 1 + 1' or 'print(1 + 1)')."
        }
      },
      required = { "code" }
    }
  },
}
