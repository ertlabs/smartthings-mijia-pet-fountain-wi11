local discovery = {}

function discovery.create_device(driver)
    return driver:try_create_device({
        type = "LAN",
        device_network_id = "miot-petwaterer-mmgg-wi11-" .. os.time(),
        label = "Mijia Pet Drinking Fountain",
        profile = "mmgg-pet-waterer-wi11-v9",
        manufacturer = "MMGG",
        model = "mmgg.pet_waterer.wi11",
        vendor_provided_label = "Mijia Pet Drinking Fountain"
    })
end

function discovery.handle_discovery(driver, opts, cont)
    if #driver:get_devices() == 0 then
        discovery.create_device(driver)
    end
end

return discovery
