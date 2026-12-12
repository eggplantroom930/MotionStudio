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
- **BootsTAPIR v2** uses Google DeepMind's released checkpoint and the `ceedd60bb9f6c9f7c74796e4445aff6c6ddf7c9b` source revision. Its ONNX export adapts coordinate order and makes the independent query ordering deterministic. Code and checkpoint are under [Apache License 2.0](ThirdParty/TAPIR-LICENSE.txt). [Source and weights](https://github.com/google-deepmind/tapnet)
- **ONNX Runtime 1.24.2** links Microsoft's static iPadOS C/C++ runtime under the MIT license. The binary checksum from Microsoft's original Swift package manifest is verified during the build. An identical mirror is available when the original download hostname fails. The runtime license is bundled alongside the model permissions. [Source](https://github.com/microsoft/onnxruntime/tree/v1.24.2)
