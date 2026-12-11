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
        bitsPerComponent = depth ?? Self.codedBitDepth(codec: codec, atoms: atoms ?? [:])
        colorPrimaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries] as? String
        transferFunction = transfer
        yCbCrMatrix = extensions[kCMFormatDescriptionExtension_YCbCrMatrix] as? String
        isHDR = ["dvhe", "dvh1", "dvav", "dva1"].contains(codec)
            || Self.hdrTransfer(transfer) || Self.hdrTransfer(alternative)
    }

    var supportsEditedExport: Bool { bitsPerComponent == 8 && !isHDR }

    func preservesColor(of source: VideoFormat) -> Bool {
        supportsEditedExport
            && (source.colorPrimaries == nil || colorPrimaries == source.colorPrimaries)
            && (source.transferFunction == nil || transferFunction == source.transferFunction)
            && (source.yCbCrMatrix == nil || yCbCrMatrix == source.yCbCrMatrix)
    }

    private static func hdrTransfer(_ value: String?) -> Bool {
        value == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
            || value == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
    }

    private static func codedBitDepth(codec: String, atoms: [String: Data]) -> Int? {
        switch codec {
        case "avc1", "avc3":
            // Baseline, Main, Extended and High profiles use 8-bit samples.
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
        default:
            return nil
        }
    }
}
