# Third-party notices

## OpenCV 4.12.0

- Upstream: https://github.com/opencv/opencv
- Revision: `49486f61fb25722cbcf586b7f4320921d46fb38e`
- Copyright: OpenCV contributors. Upstream source files retain their copyright statements.
- License: [Apache License 2.0](ThirdParty/OpenCV-LICENSE.txt). A copy is bundled in the iPad app.
- Built modules: core, imgproc, video, calib3d, features2d, flann. MotionStudio builds an unmodified upstream source archive and links static libraries through its own C-compatible tracking bridge.

The upstream source revision and archive checksum are in [ThirdParty/opencv.version](ThirdParty/opencv.version). Other packages reviewed for V2 are documented in [the upstream integration notes](docs/V2-UPSTREAMS.md).

## Local cinematic AI build

- **CoTracker3** uses the official `scaled_offline.pth` checkpoint from Meta Platforms, Inc. and the `82e02e8029753ad4ef13cf06be7f4fc5facdda4d` source revision. The ONNX model adapts the input raster, adds support points, and uses fixed windows. The program and distributed model are for noncommercial use under [CC BY-NC 4.0](ThirdParty/CoTracker-LICENSE.md). [Source](https://github.com/facebookresearch/co-tracker) · [Checkpoint](https://huggingface.co/facebook/cotracker3)
- **BootsTAPIR v2, standard TAPIR and Online BootsTAPIR** use Google DeepMind's released checkpoints and the `ceedd60bb9f6c9f7c74796e4445aff6c6ddf7c9b` source revision. Their ONNX exports adapt coordinate order and make independent query ordering deterministic. Code and checkpoints are under [Apache License 2.0](ThirdParty/TAPIR-LICENSE.txt). [Source and weights](https://github.com/google-deepmind/tapnet)
- **ONNX Runtime 1.24.2** links Microsoft's static iPadOS C/C++ runtime under the MIT license. The binary checksum from Microsoft's original Swift package manifest is verified during the build. An identical mirror is available when the original download hostname fails. The runtime license is bundled alongside the model permissions. [Source](https://github.com/microsoft/onnxruntime/tree/v1.24.2)
- **RAFT Small and Large** use TorchVision 0.22.1 and its published `C_T_V1` Small and `C_T_SKHT_V2` Large checkpoints. TorchVision distributes its implementation under [BSD-3-Clause](ThirdParty/TorchVision-LICENSE.txt). Small is identified by TorchVision as ported from the Princeton RAFT project under [BSD-3-Clause](ThirdParty/RAFT-LICENSE.txt). Large is published by TorchVision with its own training recipe. Its weight metadata does not introduce a separate per-weight license. MotionStudio verifies both original checkpoint digests and supplies the implementation notices with derived ONNX files. [TorchVision implementation and weight provenance](https://github.com/pytorch/vision/blob/v0.22.1/torchvision/models/optical_flow/raft.py) · [RAFT source and paper](https://github.com/princeton-vl/RAFT/tree/2888e15a51fa41140771d3f498ed8023cff098d1)

## Privacy detection

- **Open Image Models** publishes the YOLOv9 plate detector ONNX files. MotionStudio uses the released graph inputs and outputs and verifies the file digest for each model. The source repository at `f22000e02b30642f317cdba7755c0631638b109e` is distributed under [MIT](ThirdParty/OpenImageModels-LICENSE.txt). The release does not publish a separate per-weight license notice. The app requests weights directly from the original release only when the user chooses to download them. [Source](https://github.com/ankandrew/open-image-models) · [Official weights](https://github.com/ankandrew/open-image-models/releases/tag/assets)
- **YuNet** uses the March 2023 ONNX checkpoint in OpenCV Zoo at `48b10fa505aeb51fbd127fc60a5c660040e823b7`. Shiqi Yu's [MIT notice](ThirdParty/YuNet-LICENSE.txt) covers the contents of the model directory. MotionStudio verifies the SHA-256 in the upstream Git LFS pointer. [Model and license](https://github.com/opencv/opencv_zoo/tree/48b10fa505aeb51fbd127fc60a5c660040e823b7/models/face_detection_yunet)

## XFeat appearance matching

- **XFeat: Accelerated Features for Lightweight Image Matching** uses the VerLab model at revision `e92685f57f8318b18725c5c8c0bd28c7fe188d9a`. The upstream source and the checkpoint published in the same repository are provided under [Apache License 2.0](ThirdParty/XFeat-LICENSE.txt). MotionStudio wraps its sparse descriptor head in a fixed-size ONNX graph and uses descriptor matches when recovering a lost region. [Source and checkpoint](https://github.com/verlab/accelerated_features/tree/e92685f57f8318b18725c5c8c0bd28c7fe188d9a)
