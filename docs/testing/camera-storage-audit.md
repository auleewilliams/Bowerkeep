# Scan image storage audit

The scanner reads one card in memory. Only recognized text, field confidence and camera state leave the capture layer. The same policy applies to the manual shutter.

## Keep automated runs away from the camera

Debug builds use invented text and catalogue results in the simulator. On iPhone, a normal Debug launch uses the real camera. A UI test launch sets `BOWERKEEP_UI_TEST=1` and the app also checks for the XCTest configuration and bundle paths. These test launches take the simulated path in Debug. The authorization provider independently refuses hardware access and permission prompts during tests. The simulated scanner and catalogue are excluded from Release.

Only simulator UI tests attach screenshots. No automated screenshot should ever contain a physical viewfinder. Use the fictional catalogue when reproducing a UI test and keep any inspection of real camera activity on the device.

## Follow a frame

| Stage | Owner and lifetime |
| --- | --- |
| Live preview | An AVFoundation preview layer displays the rear camera feed. The app does not render a still for preview. |
| Live OCR | The serial camera queue borrows the sample buffer inside its delegate callback. Vision reads the title and footer synchronously at fast speed. Late frames are discarded. |
| Still | The photo delegate requests one Core Graphics image in an autorelease pool. Vision runs accurate text recognition on the two guide regions. The callback holds the image only for the synchronous read. |
| Completion | The delegate keeps the extracted text while AVFoundation finishes the capture. It passes that text back to the camera queue and clears its reference. The worker removes the delegate by capture ID. |
| Cancellation or error | Stop or interruption invalidates the run and [cancels pending Vision requests](https://developer.apple.com/documentation/vision/vnrequest/cancel()). A late photo skips conversion. The app releases its references as each synchronous call unwinds and discards any late result. No callback queues image data for later work. |

[AVFoundation rotation](https://developer.apple.com/documentation/avfoundation/avcaptureconnection/videorotationangle) applies directly to video buffers and through EXIF to photos. The portrait viewfinder accounts for aspect-fill cropping and translates the two strips to [Vision’s lower-left coordinate system](https://developer.apple.com/documentation/vision/vnimagebasedrequest/regionofinterest). An invalid crop stops recognition. The scanner never falls back to reading the whole image.

## Repeat the source audit

From the repository root, inspect the image consumers and the interfaces that carry results.

```sh
git grep -nE 'CMSampleBuffer|AVCapturePhoto|CGImage|CVPixelBuffer|VNImageRequestHandler|VNRecognizeTextRequest' -- apps/ios/Bowerkeep/Shared/Camera
git grep -nE 'PHPhotoLibrary|PhotosPicker|fileDataRepresentation|UIImageWriteToSavedPhotosAlbum|AVCapture(Movie|Audio)FileOutput|FileManager|URLSession|\.write\(|\b(log|Logger|print|dump|debugPrint)\(' -- apps/ios/Bowerkeep/Shared/Camera
git grep -nE 'CameraEvent|CameraText|StillRecognition|cancelled|autoreleasepool' -- apps/ios/Bowerkeep/Shared/Camera
```

The initial audit found no file, photo library, network, database or logging sinks in the camera module. Review new matches manually. Check that no pixel buffer, image, encoded data or captured file URL enters a UI callback, a persistence model or a network request. Card illustrations fetched from the catalogue have a separate origin.

## Verify lifetime and cancellation

The CI test suite runs `CameraCaptureTests` with synthetic objects that have no pixels. Weak references check deallocation after success, a thrown recognition error and cancellation during recognition. Cancellation before recognition must avoid creating the object at all. A blocking test double verifies that stopping the run actively cancels work. `CameraModelTests` injects callbacks after stop and restart to check that stale readings are ignored.

Simulator evidence covers code paths and synthetic object lifetime. It cannot establish physical camera accuracy, hardware buffer timing or the absence of system-managed transient buffers. On an iPhone, inspect allocations across repeated captures and cancellations, compare app container file names and sizes before and after, and check that no new pictures appear in Photos. Keep device artifacts private. Never attach a camera screenshot, scan photo, collection database or device dump to an issue or commit.
