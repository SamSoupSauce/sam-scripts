-- Minimal turn tracker: tracks only turns_used with no limit on extensions/refreshes.
local TurnGate = {}

function TurnGate.new(turns_used, turn_budget)
  local used = tonumber(turns_used) or 0
  if used < 0 then used = 0 end
  local budget = tonumber(turn_budget) or 0
  if budget < 0 then budget = 0 end
  return {
    turns_used = math.floor(used),
    turn_budget = math.floor(budget),
  }
end

function TurnGate.exhausted(gate)
  return (tonumber(gate.turns_used) or 0) >= (tonumber(gate.turn_budget) or 0)
end

function TurnGate.consume_turn(gate)
  gate.turns_used = (tonumber(gate.turns_used) or 0) + 1
  return gate.turns_used
end

function TurnGate.grant_more_turns(gate, additional_turns)
  local add = math.floor(tonumber(additional_turns) or 0)
  if add <= 0 then
    return false
  end
  local used = tonumber(gate.turns_used) or 0
  local budget = tonumber(gate.turn_budget) or 0
  if budget < used then
    budget = used
  end
  gate.turn_budget = budget + add
  return true
end

function TurnGate.build_check_in_prompt(gate)
  local used = tonumber(gate.turns_used) or 0
  return string.format(
    "You have used %d turn(s) so far. Are you still working on this task? If so, how many more turns do you need?",
    used
  )
end

function TurnGate.parse_reply(reply_text)
  local txt = tostring(reply_text or "")
  local lower = txt:lower()
  local explicit_no = lower:match("%bno%b") or lower:match("not still working") or lower:match("done working") or lower:match("no more turns")
  local num = txt:match("(%d+)%s+more%s+turns?")
    or txt:match("need%s+(%d+)%s+turns?")
    or txt:match("(%d+)%s+turns?")
    or txt:match("^(%d+)$")
  local n = tonumber(num) or 0
  if explicit_no and not txt:match("(%d+)%s+more%s+turns?") then
    return false, 0
  end
  if n > 0 then
    return true, math.floor(n)
  end
  if lower:match("%byes%b") or lower:match("still working") then
    return true, 1
  end
  return false, 0
end

return TurnGate
