-- A stand-in for DaVinci Resolve, so the script in Resolve.swift can be tested without it. Loaded in front of that script.
local function clip(path, usage)
  local sound = path:lower():match("%.wav$")
  local p = { ["File Path"] = path, FPS = "60", Usage = usage or "0", ["Synced Audio"] = "",
              Type = sound and "Audio" or (path:find("silent") and "Video" or "Video + Audio") }
  return { p = p, GetClipProperty = function(_, k) return p[k] end }
end
local function folder(name)
  local f = { clips = {}, subs = {} }
  function f:GetName() return name end
  function f:GetClipList() return self.clips end
  function f:GetSubFolderList() return self.subs end
  return f
end
local root, current = folder("Master"), nil
-- A timeline in the pool has no file path and must not be mistaken for a clip.
table.insert(root.clips, { GetClipProperty = function(_, k) return k == "Type" and "Timeline" or "" end })
if os.getenv("MOCK_USED") then
  local cam = folder("Camera"); table.insert(cam.clips, clip(os.getenv("MOCK_USED"), "2")); table.insert(root.subs, cam)
end
local mp = {}
function mp:GetRootFolder() return root end
function mp:AddSubFolder(parent, name) local f = folder(name); table.insert(parent.subs, f); return f end
function mp:SetCurrentFolder(f) current = f end
function mp:ImportMedia(paths) local out = {} for _, p in ipairs(paths) do local c = clip(p); table.insert(out, c); table.insert(current.clips, c) end return out end
function mp:AutoSyncAudio(items, s)
  local v, a = 0, 0
  for _, c in ipairs(items) do if c.p.Type == "Audio" then a = a + 1 else v = v + 1 end end
  print(("MOCK\tvideo=%d audio=%d mode=%s channel=%s keep=%s meta=%s"):format(v, a, tostring(s.mode), tostring(s.channel), tostring(s.keep), tostring(s.meta)))
  if os.getenv("MOCK_NOMATCH") then return false end
  for _, c in ipairs(items) do if c.p.Type ~= "Audio" and not c.p["File Path"]:find("nomatch") then c.p["Synced Audio"] = "mic.wav" end end
  return true
end
local project = {}
function project:GetName() return os.getenv("SLATE_NAME") end
function project:IsRenderingInProgress() return false end
function project:GetMediaPool() return mp end
function project:GetSetting() return "60" end
function project:GetTimelineCount() return 0 end
function project:SetRenderSettings() return true end
local pm = {}
function pm:GetCurrentProject() return project end
function pm:GotoRootFolder() return true end
function pm:GetProjectListInCurrentFolder() return { project:GetName() } end
function pm:GetFolderListInCurrentFolder() return {} end
function pm:SaveProject() return true end
local r = { AUDIO_SYNC_MODE = "mode", AUDIO_SYNC_CHANNEL_NUMBER = "channel", AUDIO_SYNC_RETAIN_EMBEDDED_AUDIO = "keep", AUDIO_SYNC_RETAIN_VIDEO_METADATA = "meta",
            AUDIO_SYNC_WAVEFORM = "waveform", AUDIO_SYNC_CHANNEL_AUTOMATIC = -1 }
function r:GetProjectManager() return pm end
function Resolve() return r end

