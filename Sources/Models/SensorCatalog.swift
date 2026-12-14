import Foundation

enum SensorCatalog {
    static let allSensors: [SensorDefinition] = (
        coreEDC17Sensors +
        mainPackageSensors +
        pack2Sensors +
        pack3Sensors +
        dpfIntermediateSlots +
        pyrenCLIPSensors
    )

    static let byID: [String: SensorDefinition] = {
        Dictionary(uniqueKeysWithValues: allSensors.map { ($0.id, $0) })
    }()

    static func sensor(id: String) -> SensorDefinition? {
        byID[id]
    }

    static func sensors(for ecu: ECUModule) -> [SensorDefinition] {
        allSensors.filter { $0.ecu == ecu }
    }

    static func sensors(for category: SensorCategory) -> [SensorDefinition] {
        allSensors.filter { $0.category == category }
    }

    static func pollGroups(for sensorIDs: [String]) -> [SensorPollGroup] {
        var orderedKeys: [String] = []
        var grouped: [String: [SensorDefinition]] = [:]

        for id in sensorIDs {
            guard let sensor = byID[id] else { continue }
            let key = sensor.requestGroupKey
            if grouped[key] == nil {
                orderedKeys.append(key)
                grouped[key] = [sensor]
            } else if grouped[key]?.contains(where: { $0.id == sensor.id }) == false {
                grouped[key]?.append(sensor)
            }
        }

        // Aynı ECU'ya giden istekleri ardışık sırala ki gereksiz ATSH/ATCRA CAN başlık değişimi yapılmasın
        var ecuOrder: [ECUModule] = []
        var groupsByECU: [ECUModule: [SensorPollGroup]] = [:]

        for key in orderedKeys {
            guard let list = grouped[key], let first = list.first else { continue }
            let group = SensorPollGroup(
                ecu: first.ecu,
                modeAndPID: first.modeAndPID,
                requiresFlowControl: first.requiresFlowControl,
                sensors: list
            )
            if groupsByECU[first.ecu] == nil {
                ecuOrder.append(first.ecu)
                groupsByECU[first.ecu] = [group]
            } else {
                groupsByECU[first.ecu]?.append(group)
            }
        }

        return ecuOrder.flatMap { groupsByECU[$0] ?? [] }
    }

    // MARK: - 18 EDC17C84 Doğrulanmış Temel Motor Sensörleri (7E0)

    static let coreEDC17Sensors: [SensorDefinition] = [
        SensorDefinition(
            id: "ecm_rpm",
            name: "[ECM] Motor Devri (RPM)",
            shortName: "Devir",
            ecu: .ecm,
            modeAndPID: "222002",
            equation: "((A*256)+B)/4",
            minValue: 0,
            maxValue: 6000,
            unit: "rpm",
            category: .driving,
            pollTier: .fast,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_speed",
            name: "[ECM] Araç Hızı",
            shortName: "Hız",
            ecu: .ecm,
            modeAndPID: "222003",
            equation: "((A*256)+B)*0.01",
            minValue: 0,
            maxValue: 220,
            unit: "km/h",
            category: .driving,
            pollTier: .fast,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_coolant_temp",
            name: "[ECM] Soğutma Suyu Sıcaklığı (Hararet)",
            shortName: "Hararet",
            ecu: .ecm,
            modeAndPID: "222001",
            equation: "(((A*256)+B)*0.1)-273",
            minValue: -40,
            maxValue: 130,
            unit: "°C",
            category: .engine,
            pollTier: .medium,
            decimals: 1,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_oil_temp",
            name: "[ECM] Motor Yağı Sıcaklığı",
            shortName: "Yağ °C",
            ecu: .ecm,
            modeAndPID: "222007",
            equation: "(((A*256)+B)-2730)/10",
            minValue: -40,
            maxValue: 150,
            unit: "°C",
            category: .engine,
            pollTier: .slow,
            decimals: 1,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_turbine_temp",
            name: "[ECM] Turbo Giriş Egzoz Sıcaklığı (Türbin Önü)",
            shortName: "Turbo °C",
            ecu: .ecm,
            modeAndPID: "222439",
            equation: "(((A*256)+B)-2730)/10",
            minValue: -40,
            maxValue: 1000,
            unit: "°C",
            category: .engine,
            pollTier: .medium,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_boost_abs",
            name: "[ECM] Turbo Şarj Basıncı (Mutlak)",
            shortName: "Turbo Abs",
            ecu: .ecm,
            modeAndPID: "222401",
            equation: "(A*256)+B",
            minValue: 800,
            maxValue: 2800,
            unit: "mbar",
            category: .driving,
            pollTier: .fast,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_boost_target",
            name: "[ECM] Turbo Basınç Hedefi (Setpoint)",
            shortName: "Turbo Hdf",
            ecu: .ecm,
            modeAndPID: "222402",
            equation: "(A*256)+B",
            minValue: 800,
            maxValue: 2800,
            unit: "mbar",
            category: .engine,
            pollTier: .fast,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_atmo_press",
            name: "[ECM] Atmosfer Basıncı (Barometre)",
            shortName: "Atmo",
            ecu: .ecm,
            modeAndPID: "222009",
            equation: "(A*256)+B",
            minValue: 700,
            maxValue: 1100,
            unit: "mbar",
            category: .engine,
            pollTier: .slow,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_intake_temp",
            name: "[ECM] Emme Havası Sıcaklığı (IAT)",
            shortName: "Emme °C",
            ecu: .ecm,
            modeAndPID: "22240D",
            equation: "(((A*256)+B)*0.1)-273",
            minValue: -40,
            maxValue: 100,
            unit: "°C",
            category: .engine,
            pollTier: .medium,
            decimals: 1,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_rail_press",
            name: "[ECM] Yakıt Rail Basıncı",
            shortName: "Rail Bar",
            ecu: .ecm,
            modeAndPID: "222801",
            equation: "(A*256)+B",
            minValue: 0,
            maxValue: 2000,
            unit: "bar",
            category: .driving,
            pollTier: .fast,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_rail_target",
            name: "[ECM] Yakıt Rail Basınç Hedefi",
            shortName: "Rail Hdf",
            ecu: .ecm,
            modeAndPID: "222802",
            equation: "(A*256)+B",
            minValue: 0,
            maxValue: 2000,
            unit: "bar",
            category: .engine,
            pollTier: .medium,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_soot",
            name: "[ECM] DPF Kurum Kütlesi (Soot Mass)",
            shortName: "DPF Kurum",
            ecu: .ecm,
            modeAndPID: "22242C",
            equation: "((A*256)+B)/100",
            minValue: 0,
            maxValue: 50,
            unit: "g",
            category: .dpf,
            pollTier: .medium,
            decimals: 2,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_temp",
            name: "[ECM] DPF Giriş Egzoz Sıcaklığı",
            shortName: "DPF °C",
            ecu: .ecm,
            modeAndPID: "222442",
            equation: "(((A*256)+B)-2730)/10",
            minValue: 0,
            maxValue: 800,
            unit: "°C",
            category: .dpf,
            pollTier: .medium,
            decimals: 1,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_diff_press",
            name: "[ECM] DPF Fark Basıncı (CSF)",
            shortName: "DPF Fark",
            ecu: .ecm,
            modeAndPID: "222542",
            equation: "((A*256)+B)-32768",
            minValue: -20,
            maxValue: 500,
            unit: "mbar",
            category: .dpf,
            pollTier: .medium,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_oil_dilution",
            name: "[ECM] Motor Yağı Seyrelme Oranı (Mazot)",
            shortName: "Yağ Seyrelme",
            ecu: .ecm,
            modeAndPID: "222489",
            equation: "((A*256)+B)/655",
            minValue: 0,
            maxValue: 15,
            unit: "%",
            category: .dpf,
            pollTier: .medium,
            decimals: 2,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_engine_load",
            name: "[ECM] Hesaplanan Motor Yükü",
            shortName: "Motor Yük",
            ecu: .ecm,
            modeAndPID: "22F404",
            equation: "A*0.392157",
            minValue: 0,
            maxValue: 100,
            unit: "%",
            category: .driving,
            pollTier: .fast,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_pedal_pos",
            name: "[ECM] Gaz Pedalı Pozisyonu (Kalibreli)",
            shortName: "Gaz %",
            ecu: .ecm,
            modeAndPID: "22202E",
            equation: "((A*256)+B)/8",
            minValue: 0,
            maxValue: 100,
            unit: "%",
            category: .driving,
            pollTier: .fast,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_maf",
            name: "[ECM] Hava Akışmetre (MAF)",
            shortName: "MAF",
            ecu: .ecm,
            modeAndPID: "22F410",
            equation: "((A*256)+B)/100",
            minValue: 0,
            maxValue: 200,
            unit: "g/s",
            category: .engine,
            pollTier: .medium,
            decimals: 1,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_egr_cmd",
            name: "[ECM] EGR Valf Komutu",
            shortName: "EGR %",
            ecu: .ecm,
            modeAndPID: "22F42C",
            equation: "A*0.392157",
            minValue: 0,
            maxValue: 100,
            unit: "%",
            category: .dpf,
            pollTier: .medium,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dtc_dist",
            name: "[ECM] Arıza Silmeden Beri Mesafe",
            shortName: "DTC KM",
            ecu: .ecm,
            modeAndPID: "22F431",
            equation: "(A*256)+B",
            minValue: 0,
            maxValue: 65535,
            unit: "km",
            category: .expertise,
            pollTier: .onDemand,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        )
    ]

    // MARK: - 7 Ara DPF Rejenerasyon Döngü Aralığı (22255A multi-frame)

    static let dpfIntermediateSlots: [SensorDefinition] = [
        SensorDefinition(
            id: "ecm_dpf_int_3",
            name: "[ECM Ekspertiz] DPF Rejen Aralığı (3 Önceki)",
            shortName: "DPF Ara 3",
            ecu: .ecm,
            modeAndPID: "22255A",
            equation: "(O*256)+P",
            minValue: 0,
            maxValue: 2000,
            unit: "km",
            category: .dpf,
            pollTier: .onDemand,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_int_4",
            name: "[ECM Ekspertiz] DPF Rejen Aralığı (4 Önceki)",
            shortName: "DPF Ara 4",
            ecu: .ecm,
            modeAndPID: "22255A",
            equation: "(M*256)+N",
            minValue: 0,
            maxValue: 2000,
            unit: "km",
            category: .dpf,
            pollTier: .onDemand,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_int_5",
            name: "[ECM Ekspertiz] DPF Rejen Aralığı (5 Önceki)",
            shortName: "DPF Ara 5",
            ecu: .ecm,
            modeAndPID: "22255A",
            equation: "(K*256)+L",
            minValue: 0,
            maxValue: 2000,
            unit: "km",
            category: .dpf,
            pollTier: .onDemand,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_int_6",
            name: "[ECM Ekspertiz] DPF Rejen Aralığı (6 Önceki)",
            shortName: "DPF Ara 6",
            ecu: .ecm,
            modeAndPID: "22255A",
            equation: "(I*256)+J",
            minValue: 0,
            maxValue: 2000,
            unit: "km",
            category: .dpf,
            pollTier: .onDemand,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_int_7",
            name: "[ECM Ekspertiz] DPF Rejen Aralığı (7 Önceki)",
            shortName: "DPF Ara 7",
            ecu: .ecm,
            modeAndPID: "22255A",
            equation: "(G*256)+H",
            minValue: 0,
            maxValue: 2000,
            unit: "km",
            category: .dpf,
            pollTier: .onDemand,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_int_8",
            name: "[ECM Ekspertiz] DPF Rejen Aralığı (8 Önceki)",
            shortName: "DPF Ara 8",
            ecu: .ecm,
            modeAndPID: "22255A",
            equation: "(E*256)+F",
            minValue: 0,
            maxValue: 2000,
            unit: "km",
            category: .dpf,
            pollTier: .onDemand,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        ),
        SensorDefinition(
            id: "ecm_dpf_int_9",
            name: "[ECM Ekspertiz] DPF Rejen Aralığı (9 Önceki)",
            shortName: "DPF Ara 9",
            ecu: .ecm,
            modeAndPID: "22255A",
            equation: "(C*256)+D",
            minValue: 0,
            maxValue: 2000,
            unit: "km",
            category: .dpf,
            pollTier: .onDemand,
            decimals: 0,
            requiresFlowControl: false,
            sourceTag: .coreEDC17
        )
    ]
}
