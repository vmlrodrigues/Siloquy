import Foundation

/// FluidAudio's .int8 still selects Encoder.mlmodelc, the original LUT6
/// export. Both files are in one commit, so a repo SHA alone is ambiguous.
struct ParakeetRevision: Sendable {
    struct File: Equatable, Sendable {
        let path: String
        let bytes: Int64
        let sha256: String
    }

    let commit: String
    let encoder: String
    let files: [File]
    var id: String { "\(commit)/\(encoder)" }
    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    // FluidInference/parakeet-tdt-0.6b-v{2,3}-coreml. Pin only files required
    // for inference when identifying existing installs. Analytics and metadata
    // may be absent. Every file we download is pinned, including analytics.
    static let english = Self(
        commit: "ee09c569f73759e6d44c9bd16766f477b2b36d39", encoder: "Encoder.mlmodelc",
        files: [
            File(path: "coremldata.bin", bytes: 485, sha256: "4def7aa848599ad0e17a8b9a982edcdbf33cf92e1f4b798de32e2ca0bc74b030"),
            originalGraph,
            File(path: "weights/weight.bin", bytes: 445_187_200, sha256: "4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e")
        ]
    )

    // Keep the existing encoder fingerprint for older V2 installations.
    // New downloads verify the entire export, including the vocabulary.
    static let englishComponents: [File] = [
        File(path: "Decoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "46de1a6fe2e49d19a2125bc91acf020df7f2aea84ba821532aade8427a440b05"),
        File(path: "Decoder.mlmodelc/coremldata.bin", bytes: 554, sha256: "d200ca07694a347f6d02a3886a062ae839831e094e443222f2e48a14945966a8"),
        File(path: "Decoder.mlmodelc/metadata.json", bytes: 3_427, sha256: "90a279b822496316458febc0ce761ab05954fadd9d66aa97bea077a35fc8f2b2"),
        File(path: "Decoder.mlmodelc/model.mil", bytes: 13_106, sha256: "7b95a5a6b672c652000348a67b6d4d92bb8e176b978c6666fe73c28a4d7ec579"),
        File(path: "Decoder.mlmodelc/weights/weight.bin", bytes: 14_429_952, sha256: "27d26890221d82322c1092fd99d7b40578e435d5cf4b83c887c42603caf97aba"),
        File(path: "Encoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
        File(path: "Encoder.mlmodelc/metadata.json", bytes: 2_926, sha256: "58222fbc48c13c49d9715567803cd50cb9c23e4360462e0f8ffcea59a2c73c63"),
        File(path: "JointDecision.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "f1183ba213bb94a918c8d2cad19ab045320618f97f6ca662245b3936d7b090f7"),
        File(path: "JointDecision.mlmodelc/coremldata.bin", bytes: 534, sha256: "e2c6752f1c8cf2d3f6f26ec93195c9bfa759ad59edf9f806696a138154f96f11"),
        File(path: "JointDecision.mlmodelc/metadata.json", bytes: 2_936, sha256: "ba8d309417b9acd4a175fdb15687de6a941db2f5b06666a60e7cf3cc8e2d3c3c"),
        File(path: "JointDecision.mlmodelc/model.mil", bytes: 9_722, sha256: "93bf82042235127cb81ab537dcae47a1c2e7e242ce4ffdaf772981b45eedc4f0"),
        File(path: "JointDecision.mlmodelc/weights/weight.bin", bytes: 3_453_388, sha256: "ca22a65903a05e64137677da608077578a8606090a598abf4875fa6199aaa19d"),
        File(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "03ab3c1327a054c54c07a40325db967ec574f2c91dcc8192bfa44aa561bcf2d8"),
        File(path: "Preprocessor.mlmodelc/coremldata.bin", bytes: 494, sha256: "d88ea1fc349459c9e100d6a96688c5b29a1f0d865f544be103001724b986b6d6"),
        File(path: "Preprocessor.mlmodelc/metadata.json", bytes: 2_974, sha256: "fb16c581ff5e1b962e7cb2181ed892cd32f9f84c12b6e80ff3e089f28e35bcbb"),
        File(path: "Preprocessor.mlmodelc/model.mil", bytes: 27_166, sha256: "3e06d16fd061294c8a75be68c43a3b1ed1f593d4a9c35249e9cdbccadc59721e"),
        File(path: "Preprocessor.mlmodelc/weights/weight.bin", bytes: 298_880, sha256: "a5f7df6c7f47147ae9486fe18cc7792f9a44d093ec3c6a11e91ef2dc363c48dc"),
        File(path: "config.json", bytes: 3, sha256: "ca3d163bab055381827226140568f3bef7eaac187cebd76878e0b63e9e442356"),
        File(path: "parakeet_vocab.json", bytes: 18_762, sha256: "57019fe3c745772ca83a1b048a4bb951cd51329504ea33d4d83316b96e279a97")
    ]

    static var englishDownloadBytes: Int64 {
        englishComponents.reduce(english.bytes) { $0 + $1.bytes }
    }

    private static let originalGraph = File(
        path: "model.mil", bytes: 959_769, sha256: "ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808"
    )
    private static let multilingualCommit = "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe"
    static let multilingual = Self(
        commit: multilingualCommit, encoder: "Encoder.mlmodelc",
        files: [
            File(path: "coremldata.bin", bytes: 485, sha256: "d48034a167a82e88fc3df64f60af963ab3983538271175b8319e7d5720a0fb86"),
            originalGraph,
            File(path: "weights/weight.bin", bytes: 445_187_200, sha256: "e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421")
        ]
    )

    // https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/blob/7dd20fe6b1797d35f5e3307e8b1732d9a178edfe/config.json
    static let multilingualInt8 = Self(
        commit: multilingualCommit, encoder: "Encoder_v2.mlmodelc",
        files: [
            File(path: "analytics/coremldata.bin", bytes: 243, sha256: "af98d71151609799efbbffc00112fcba4bd91adf0b01135a982c574e91822f9c"),
            File(path: "coremldata.bin", bytes: 478, sha256: "70628bd4fd25fb554cc0cebc31356723930c885480132bf3ecd1b5dbe71dd0a2"),
            File(path: "model.mil", bytes: 1_002_653, sha256: "abc621390840dd064e6833dc098101706621e47e17119ead904f8c383211dd1d"),
            File(path: "weights/weight.bin", bytes: 594_211_328, sha256: "8d2c79e15a4545e08fe3a21fe741e42b8bf24329db81de8fdfacd92388ea5a66")
        ]
    )

    // Complete supporting bundles at multilingualInt8.commit. Their paths
    // start at the repository root, alongside Encoder_v2.mlmodelc.
    static let multilingualComponents: [File] = [
        File(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
        File(path: "Preprocessor.mlmodelc/coremldata.bin", bytes: 486, sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
        File(path: "Preprocessor.mlmodelc/metadata.json", bytes: 2_841, sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
        File(path: "Preprocessor.mlmodelc/model.mil", bytes: 28_181, sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
        File(path: "Preprocessor.mlmodelc/weights/weight.bin", bytes: 491_072, sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
        File(path: "Decoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350"),
        File(path: "Decoder.mlmodelc/coremldata.bin", bytes: 554, sha256: "18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99"),
        File(path: "Decoder.mlmodelc/metadata.json", bytes: 3_427, sha256: "a39e93cd8371b8ded92635c7804fcd0590f0d1dd9415c6d19a0484be073077d9"),
        File(path: "Decoder.mlmodelc/model.mil", bytes: 13_110, sha256: "ef2a0a281695398a62fde86ac269c68f73d5b578d7ed3b31f2ba91a2d1ea1f35"),
        File(path: "Decoder.mlmodelc/weights/weight.bin", bytes: 23_604_992, sha256: "48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41"),
        File(path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "26def4bf73dd56d29dee21c8ef97cb8969e62f6120ed1adc91e46828e2737b6c"),
        File(path: "JointDecisionv3.mlmodelc/coremldata.bin", bytes: 521, sha256: "f5fc08b741400f0088492c9e839418b1e18522f19cba28d361dd030c5f398342"),
        File(path: "JointDecisionv3.mlmodelc/metadata.json", bytes: 3_453, sha256: "d9307211b9a37e0f0ac260c7660b1571a3de25841035cfdf9b58fd40425f890f"),
        File(path: "JointDecisionv3.mlmodelc/model.mil", bytes: 11_775, sha256: "be60732943389a047175111a83f8839f3eb39d4803adafa828a0871b2f39818d"),
        File(path: "JointDecisionv3.mlmodelc/weights/weight.bin", bytes: 12_642_764, sha256: "4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e"),
        File(path: "parakeet_vocab.json", bytes: 151_122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735")
    ]

    static var multilingualDownloadBytes: Int64 {
        multilingualComponents.reduce(multilingualInt8.bytes) { $0 + $1.bytes }
    }

    /// Optional updates only need the encoder. A first install also needs
    /// the decoder, preprocessor, joint and vocabulary from the same commit.
    func manifest(including components: [File]) -> [File] {
        components + files.map { File(path: "\(encoder)/\($0.path)", bytes: $0.bytes, sha256: $0.sha256) }
    }

    func snapshot(in directory: URL, including components: [File] = []) -> [LocalModelFile]? {
        var snapshot: [LocalModelFile] = []
        for file in manifest(including: components) {
            guard let local = LocalModelFile(directory.appendingPathComponent(file.path)),
                  local.bytes == file.bytes else { return nil }
            snapshot.append(local)
        }
        return snapshot
    }

    func verify(in directory: URL, including components: [File] = []) async throws -> [LocalModelFile] {
        try verifiedSnapshot(in: directory, including: components, cancellable: true)
    }

    /// Keep async downloads cancellable. A synchronous readiness query can
    /// run from a cancelled view task and must still give a consistent answer.
    func verifiedSnapshot(in directory: URL, including components: [File], cancellable: Bool) throws -> [LocalModelFile] {
        guard let before = snapshot(in: directory, including: components),
              try matches(before, including: components, cancellable: cancellable),
              snapshot(in: directory, including: components) == before else { throw CocoaError(.fileReadCorruptFile) }
        return before
    }

    /// A mismatch is distinct from a failed read. Only the former can be cached.
    func matches(_ snapshot: [LocalModelFile], including components: [File] = [], cancellable: Bool) throws -> Bool {
        let expected = manifest(including: components)
        guard expected.count == snapshot.count else { throw CocoaError(.fileReadCorruptFile) }
        for (file, local) in zip(expected, snapshot) {
            if try LocalModelFile.streamChecksum(local.url, cancellable: cancellable) != file.sha256 { return false }
        }
        return true
    }
}
