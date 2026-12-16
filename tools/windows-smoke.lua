local obs = obslua
local color

local function release_source()
    if color then
        obs.obs_source_dec_showing(color)
        obs.obs_source_release(color)
        color = nil
    end
end

local function capture()
    obs.timer_remove(capture)
    obs.obs_frontend_take_source_screenshot(color)
end

local function on_event(event)
    if event == obs.OBS_FRONTEND_EVENT_SCREENSHOT_TAKEN and color then
        release_source()
        obs.script_log(obs.LOG_INFO, "StreamFX smoke: screenshot complete")
    end
end

function script_load()
    obs.script_log(obs.LOG_INFO, "StreamFX smoke: OBS " .. obs.obs_get_version_string())
    obs.obs_frontend_add_event_callback(on_event)
    local settings = obs.obs_data_create()
    obs.obs_data_set_int(settings, "width", 256)
    obs.obs_data_set_int(settings, "height", 128)
    obs.obs_data_set_int(settings, "color", 0xff000080)
    color = obs.obs_source_create_private("color_source_v3", "Red", settings)
    obs.obs_data_release(settings)
    assert(color, "Could not create the OBS color source")
    obs.obs_source_inc_showing(color)

    settings = obs.obs_data_create()
    obs.obs_data_set_int(settings, "Camera.Mode", 0) -- Orthographic
    obs.obs_data_set_double(settings, "Scale.X", 50)
    obs.obs_data_set_bool(settings, "Mipmapping", true)
    local filter = obs.obs_source_create_private("streamfx-filter-transform", "Half width", settings)
    obs.obs_data_release(settings)
    assert(filter, "Could not create the StreamFX 3D Transform filter")
    obs.obs_source_filter_add(color, filter)
    local attached = obs.obs_source_get_type(filter) == obs.OBS_SOURCE_TYPE_FILTER
        and obs.obs_filter_get_parent(filter) ~= nil and obs.obs_source_enabled(filter)
    obs.obs_source_release(filter)
    assert(attached, "StreamFX 3D Transform was not attached and enabled")
    obs.script_log(obs.LOG_INFO, "StreamFX smoke: streamfx-filter-transform attached")

    -- Keep the top half sharp as a reference for the masked Gaussian edge.
    settings = obs.obs_data_create()
    obs.obs_data_set_string(settings, "Filter.Blur.Type", "gaussian")
    obs.obs_data_set_double(settings, "Filter.Blur.Size", 25.0)
    obs.obs_data_set_bool(settings, "Filter.Blur.Mask", true)
    obs.obs_data_set_double(settings, "Filter.Blur.Mask.Region.Top", 50.0)
    local blur = assert(obs.obs_source_create_private("streamfx-filter-blur", "Gaussian", settings))
    obs.obs_data_release(settings)
    obs.obs_source_filter_add(color, blur)
    obs.obs_source_release(blur)

    -- Scene preload runs after module registration. Allow video ticks for the transform mesh.
    obs.timer_add(capture, 1000)
end

function script_unload()
    release_source()
end
