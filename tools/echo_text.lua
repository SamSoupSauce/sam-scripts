-- ~/.ss/tools/echo_text.lua
-- Simple tool that prints the provided text to the console (captured by ss tool output).

local M = {}

M.spec = {
  type = "function",
  ["function"] = {
    name = "echo_text",
    description = "Print the given text to the console (captured in the tool output). Use for simple echo/debug messages.",
    parameters = {
      type = "object",
      properties = {
        text = {
          type = "string",
          description = "The text to print."
        }
      },
      required = { "text" }
    }
  }
}

function M.run(args)
  local text = type(args) == "table" and args.text or nil
  if type(text) ~= "string" then
    return "error: 'text' must be a string"
  end
  print(text)
  return text
end

return M
