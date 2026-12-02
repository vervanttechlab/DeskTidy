DeskTidy is a SwiftUI and PDFKit macOS live folder browser and sample file-review prototype.
Read docs/STATUS.md first. Sources contains the app and review model.
Build with ./build.sh. Launch with open DeskTidy.app.
Test with swiftc Sources/FolderDeletion.swift Sources/CopySearch.swift Sources/LiveActions.swift Sources/FolderItem.swift Sources/Review.swift Tests/main.swift -o /tmp/desktidy-review-test && /tmp/desktidy-review-test.
Keep the sample workflow isolated from real files.
