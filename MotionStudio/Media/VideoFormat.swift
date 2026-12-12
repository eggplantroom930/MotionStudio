import AVFoundation

struct VideoFormat: Equatable {
    let codec: String
    let bitsPerComponent: Int?
    let colorPrimaries: String?
    let transferFunction: String?
    let yCbCrMatrix: String?
    let isHDR: Bool

    init(_ description: CMFormatDescription) {
        let subtype = CMFormatDescriptionGetMediaSubType(description)
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: subtype >> $0) }
        let codec = String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08X", subtype)
        let extensions = CMFormatDescriptionGetExtensions(description).map { $0 as NSDictionary } ?? NSDictionary()
        let atoms = extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Data]
        let depth = (extensions[kCMFormatDescriptionExtension_BitsPerComponent] as? NSNumber)?.intValue
        let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String
        let alternative = extensions[kCMFormatDescriptionExtension_AlternativeTransferCharacteristics] as? String

        self.codec = codec
        let validDepth = depth.flatMap { (8...16).contains($0) ? $0 : nil }
        let codedDepth = Self.codedBitDepth(codec: codec, atoms: atoms ?? [:], description: description)
        if let validDepth, let codedDepth { bitsPerComponent = max(validDepth, codedDepth) }
        else { bitsPerComponent = validDepth ?? codedDepth }
        colorPrimaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries] as? String
        transferFunction = transfer
        yCbCrMatrix = extensions[kCMFormatDescriptionExtension_YCbCrMatrix] as? String
        isHDR = ["dvhe", "dvh1", "dvav", "dva1"].contains(codec) || atoms?["dvcC"] != nil || atoms?["dvvC"] != nil
            || Self.hdrTransfer(transfer) || Self.hdrTransfer(alternative)
    }

    var supportsEditedExport: Bool { bitsPerComponent == 8 && !isHDR }

    var needsRec709ForEditedExport: Bool {
        supportsEditedExport && Self.isXVYCCTransfer(transferFunction)
    }

    static func isXVYCCTransfer(_ value: String?) -> Bool {
        ["TransferFunction#11", "IEC_61966_2_4", "IEC_61966-2-4"].contains(value ?? "")
    }

    private static func hdrTransfer(_ value: String?) -> Bool {
        value == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
            || value == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
            || value == "TransferFunction#16" || value == "TransferFunction#18"
    }

    private static func codedBitDepth(codec: String, atoms: [String: Data], description: CMFormatDescription) -> Int? {
        switch codec {
        case "avc1", "avc3":
            if let depth = h264ParameterSetBitDepth(description) { return depth }
            guard let config = atoms["avcC"], config.count >= 7, config.first == 1,
                  [66, 77, 88, 100].contains(config[config.startIndex + 1]) else { return nil }
            return 8
        case "hvc1", "hev1", "dvhe", "dvh1":
            guard let config = atoms["hvcC"], config.count >= 23, config.first == 1 else { return nil }
            // HEVCDecoderConfigurationRecord stores luma and chroma depth minus 8.
            let luma = config[config.startIndex + 17] & 0x07
            let chroma = config[config.startIndex + 18] & 0x07
            return 8 + Int(max(luma, chroma))
        case "apco", "apcs", "apcn", "apch":
            return 10
        case "420v", "420f", "2vuy", "yuvs", "BGRA", "ARGB", "24BG":
            return 8
        case "x420", "xf20", "x422", "xf22", "x444", "xf44":
            return 10
        default:
            return nil
        }
    }

    private static func h264ParameterSetBitDepth(_ description: CMFormatDescription) -> Int? {
        var count = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            description, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
        ) == noErr else { return nil }
        var maximumDepth: Int?
        for index in 0..<min(count, 64) {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                description, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            )
            if status == noErr, let pointer, size > 4,
               let depth = h264SPSBitDepth(Data(bytes: pointer, count: min(size, 256))) {
                maximumDepth = max(maximumDepth ?? depth, depth)
            }
        }
        return maximumDepth
    }

    static func h264SPSBitDepth(_ unit: Data) -> Int? {
        guard unit.count >= 4, let header = unit.first, header & 0x1f == 7 else { return nil }
        var bytes: [UInt8] = []
        var precedingZeros = 0
        for byte in unit.dropFirst() {
            if precedingZeros >= 2 && byte == 3 {
                precedingZeros = 0
                continue
            }
            bytes.append(byte)
            precedingZeros = byte == 0 ? precedingZeros + 1 : 0
        }
        guard let profile = bytes.first else { return nil }
        if [66, 77, 88].contains(profile) { return 8 }
        guard [44, 83, 86, 100, 110, 118, 122, 128, 134, 135, 138, 139, 144, 244].contains(profile) else { return nil }
        var reader = SPSReader(bytes: bytes, offset: 24)
        guard reader.unsignedExpGolomb() != nil, let chroma = reader.unsignedExpGolomb(), chroma <= 3 else { return nil }
        if chroma == 3, reader.bit() == nil { return nil }
        guard let luma = reader.unsignedExpGolomb(), let color = reader.unsignedExpGolomb(),
              luma <= 6, color <= 6 else { return nil }
        return 8 + max(luma, color)
    }

    private struct SPSReader {
        let bytes: [UInt8]
        var offset: Int

        mutating func bit() -> Int? {
            guard offset / 8 < bytes.count else { return nil }
            defer { offset += 1 }
            return Int((bytes[offset / 8] >> (7 - offset % 8)) & 1)
        }

        mutating func unsignedExpGolomb() -> Int? {
            var zeros = 0
            while let value = bit() {
                if value == 1 {
                    var suffix = 0
                    for _ in 0..<zeros {
                        guard let digit = bit() else { return nil }
                        suffix = suffix * 2 + digit
                    }
                    return (1 << zeros) - 1 + suffix
                }
                zeros += 1
                if zeros > 20 { return nil }
            }
            return nil
        }
    }
}
