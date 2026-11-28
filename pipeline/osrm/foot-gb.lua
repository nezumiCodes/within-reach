-- UK walking rules for OSRM (docs/superpowers/specs/2026-11-22-walking-rules-and-reachable-pharmacies-design.md).
--
-- OSRM's stock foot.lua, loaded unchanged, plus:
--   * cycle paths, unless tagged foot=no. Cycle paths not signed for walkers (no foot=yes,
--     designated or permissive) get the excludable class "cycleway", so the pipeline can tell
--     when a walk needs one;
--   * bridleways (pedestrians have a legal right of way);
--   * trunk roads, only where a pavement or foot access is tagged;
--   * roads whose pavement is mapped as a separate way (sidewalk=separate), which the stock
--     profile drops, at a cost, so a connected pavement is still preferred;
--   * back lanes (service=alley) are never a start or end point, so a postcode or pharmacy is
--     placed on the street rather than on the lane behind it.
api_version = 4

-- OSRM puts the profile's own folder on the Lua path; the stock profile's require('lib/...')
-- needs /opt as well.
package.path = '/opt/?.lua;' .. package.path
local stock = dofile('/opt/foot.lua')

local FOOT_OK = Set { 'yes', 'designated', 'permissive' }
local PAVEMENT = Set { 'both', 'left', 'right', 'yes' }
local SIDEWALK_KEYS = { 'sidewalk', 'sidewalk:both', 'sidewalk:left', 'sidewalk:right' }

local function has_pavement(way)
  for _, key in ipairs(SIDEWALK_KEYS) do
    if PAVEMENT[way:get_value_by_key(key)] then
      return true
    end
  end
  return false
end

-- Roads whose pavement is mapped as a separate way (sidewalk=separate and the :both/:left/:right
-- forms). The stock profile drops them; where the mapped pavements don't join up, that leaves
-- walking islands (Crowthorne). Here they stay walkable at a cost: their weight per metre is
-- 1/SEPARATE_FACTOR of a normal way's, so a connected pavement is still preferred, while the
-- walking time shown (duration) stays at the normal walking speed. OSRM ignores rates while the
-- weight is named 'duration', so the weight gets its own name and every way gets a rate.
local SEPARATE_FACTOR = 0.8

local function sidewalk_separate(way)
  for _, key in ipairs(SIDEWALK_KEYS) do
    if way:get_value_by_key(key) == 'separate' then
      return true
    end
  end
  return false
end

-- A stand-in for the way that hides the sidewalk tags, so the stock rules process it as a road
-- with no pavement information.
local function without_sidewalk_tags(way)
  local hidden = {}
  for _, key in ipairs(SIDEWALK_KEYS) do
    hidden[key] = true
  end
  return setmetatable({}, {
    __index = function(_, name)
      if name == 'get_value_by_key' then
        return function(_, key)
          if hidden[key] then
            return nil
          end
          return way:get_value_by_key(key)
        end
      end
      local member = way[name]
      if type(member) == 'function' then
        return function(_, ...)
          return member(way, ...)
        end
      end
      return member
    end,
  })
end

local function setup()
  local profile = stock.setup()
  for _, highway in ipairs({ 'cycleway', 'bridleway', 'trunk', 'trunk_link' }) do
    profile.speeds.highway[highway] = profile.default_speed
  end
  profile.classes = Sequence { 'cycleway' }
  profile.excludable = Sequence { Set { 'cycleway' } }
  profile.properties.weight_name = 'walk'
  return profile
end

local function process_way(profile, way, result, relations)
  local highway = way:get_value_by_key('highway')
  local foot = way:get_value_by_key('foot')
  if (highway == 'trunk' or highway == 'trunk_link') and not FOOT_OK[foot] and not has_pavement(way) then
    return
  end
  stock.process_way(profile, way, result, relations)
  local factor = 1
  -- Only ways the stock rules dropped are retried, so an explicit foot access tag still wins
  -- and roads dropped for any other reason (access=no and so on) stay dropped.
  local dropped = result.forward_mode == mode.inaccessible
    and result.backward_mode == mode.inaccessible
  if dropped and sidewalk_separate(way) then
    stock.process_way(profile, without_sidewalk_tags(way), result, relations)
    factor = SEPARATE_FACTOR
  end
  if result.duration > 0 then
    -- ferries and movable bridges: a duration for the whole way
    result.weight = result.duration / factor
  end
  if result.forward_mode ~= mode.inaccessible and result.forward_speed > 0 then
    result.forward_rate = result.forward_speed / 3.6 * factor
  end
  if result.backward_mode ~= mode.inaccessible and result.backward_speed > 0 then
    result.backward_rate = result.backward_speed / 3.6 * factor
  end
  -- Back lanes stay walkable, but nothing is placed on one: a shop's point that's a few metres
  -- nearer the lane behind it than the street in front (Great Hollands Square) would otherwise
  -- make every walk end round the back. Driveways are left alone: many rural homes are reached
  -- only by a long private drive.
  if highway == 'service' and way:get_value_by_key('service') == 'alley' then
    result.is_startpoint = false
  end
  if highway == 'cycleway' and not FOOT_OK[foot] then
    result.forward_classes['cycleway'] = true
    result.backward_classes['cycleway'] = true
  end
end

return {
  setup = setup,
  process_way = process_way,
  process_node = stock.process_node,
  process_turn = function(profile, turn)
    stock.process_turn(profile, turn)
    turn.weight = turn.duration
  end,
  process_relation = stock.process_relation,
}
