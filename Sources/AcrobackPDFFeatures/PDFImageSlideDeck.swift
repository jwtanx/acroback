import CoreGraphics
import Foundation
import ImageIO

/// Builds a basic PPTX in which each PDF page is represented by a single slide image.
/// This keeps the appearance but does not create editable slide text or shapes.
enum PDFImageSlideDeck {
    private static let slideWidth = 9_144_000
    private static let slideHeight = 6_858_000
    private static let relationshipsNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let drawingNamespace = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let presentationNamespace = "http://schemas.openxmlformats.org/presentationml/2006/main"

    static func makePPTX(jpegPages: [Data]) throws -> Data {
        guard !jpegPages.isEmpty else { throw LibreOfficeConversionService.Failure.outputMissing }
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent("acroback-pptx-\(UUID().uuidString)", isDirectory: true)
        let archiveURL = directory.appendingPathComponent("PDF pages.pptx")
        let staging = directory.appendingPathComponent("package", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }

        try makeDirectoryStructure(staging)
        for (index, page) in jpegPages.enumerated() {
            guard let source = CGImageSourceCreateWithData(page as CFData, nil),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
                throw LibreOfficeConversionService.Failure.outputMissing
            }
            try page.write(to: staging.appendingPathComponent("ppt/media/page\(index + 1).jpg"), options: .atomic)
        }

        try write("[Content_Types].xml", to: staging, contents: contentTypes(slideCount: jpegPages.count))
        try write("_rels/.rels", to: staging, contents: rootRelationships)
        try write("ppt/presentation.xml", to: staging, contents: presentation(slideCount: jpegPages.count))
        try write("ppt/_rels/presentation.xml.rels", to: staging, contents: presentationRelationships(slideCount: jpegPages.count))
        try write("ppt/slideMasters/slideMaster1.xml", to: staging, contents: slideMaster)
        try write("ppt/slideMasters/_rels/slideMaster1.xml.rels", to: staging, contents: masterRelationships)
        try write("ppt/slideLayouts/slideLayout1.xml", to: staging, contents: slideLayout)
        try write("ppt/slideLayouts/_rels/slideLayout1.xml.rels", to: staging, contents: layoutRelationships)
        try write("ppt/theme/theme1.xml", to: staging, contents: theme)
        for index in jpegPages.indices {
            try write("ppt/slides/slide\(index + 1).xml", to: staging, contents: slide(index: index + 1, image: jpegPages[index]))
            try write("ppt/slides/_rels/slide\(index + 1).xml.rels", to: staging, contents: slideRelationships(index: index + 1))
        }

        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = staging
        zip.arguments = ["-q", "-r", archiveURL.path, "."]
        do {
            try zip.run()
            zip.waitUntilExit()
        } catch {
            throw LibreOfficeConversionService.Failure.couldNotLaunch(error.localizedDescription)
        }
        guard zip.terminationStatus == 0,
              let result = try? Data(contentsOf: archiveURL),
              result.starts(with: Data([0x50, 0x4b, 0x03, 0x04])) else {
            throw LibreOfficeConversionService.Failure.outputMissing
        }
        return result
    }

    private static func makeDirectoryStructure(_ root: URL) throws {
        let paths = [
            "_rels", "ppt", "ppt/_rels", "ppt/media", "ppt/slides", "ppt/slides/_rels",
            "ppt/slideMasters", "ppt/slideMasters/_rels", "ppt/slideLayouts", "ppt/slideLayouts/_rels", "ppt/theme"
        ]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for path in paths {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path, isDirectory: true), withIntermediateDirectories: true)
        }
    }

    private static func write(_ relativePath: String, to root: URL, contents: String) throws {
        let destination = root.appendingPathComponent(relativePath)
        try Data(contents.utf8).write(to: destination, options: .atomic)
    }

    private static func contentTypes(slideCount: Int) -> String {
        let slideOverrides = (1...slideCount).map {
            #"<Override PartName="/ppt/slides/slide\#($0).xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>"#
        }.joined()
        return #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="jpg" ContentType="image/jpeg"/><Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/><Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/><Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/><Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>\#(slideOverrides)</Types>"#
    }

    private static let rootRelationships = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/></Relationships>"#

    private static func presentation(slideCount: Int) -> String {
        let ids = (0..<slideCount).map { #"<p:sldId id="\#(256 + $0)" r:id="rId\#($0 + 2)"/>"# }.joined()
        return #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:sldIdLst>\#(ids)</p:sldIdLst><p:sldSz cx="\#(slideWidth)" cy="\#(slideHeight)" type="screen4x3"/><p:notesSz cx="6858000" cy="9144000"/><p:defaultTextStyle/></p:presentation>"#
    }

    private static func presentationRelationships(slideCount: Int) -> String {
        let slides = (0..<slideCount).map {
            #"<Relationship Id="rId\#($0 + 2)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide\#($0 + 1).xml"/>"#
        }.joined()
        return #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>\#(slides)</Relationships>"#
    }

    private static func slide(index: Int, image: Data) -> String {
        let dimensions = imageDimensions(image)
        let imageRatio = dimensions.width / dimensions.height
        let slideRatio = Double(slideWidth) / Double(slideHeight)
        let width: Int
        let height: Int
        if imageRatio > slideRatio {
            width = slideWidth
            height = max(1, Int(Double(slideWidth) / imageRatio))
        } else {
            height = slideHeight
            width = max(1, Int(Double(slideHeight) * imageRatio))
        }
        let x = (slideWidth - width) / 2
        let y = (slideHeight - height) / 2
        return #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld name="PDF page \#(index)"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr><p:pic><p:nvPicPr><p:cNvPr id="2" name="PDF page \#(index)"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="rId2"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr><a:xfrm><a:off x="\#(x)" y="\#(y)"/><a:ext cx="\#(width)" cy="\#(height)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"#
    }

    private static func slideRelationships(index: Int) -> String {
        #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/page\#(index).jpg"/></Relationships>"#
    }

    private static let groupTree = #"<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>"#

    private static let slideMaster = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld name="Acroback"><p:spTree>\#(groupTree)</p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="1" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>"#

    private static let masterRelationships = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/></Relationships>"#

    private static let slideLayout = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank" preserve="1"><p:cSld name="Blank"><p:spTree>\#(groupTree)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"#

    private static let layoutRelationships = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/></Relationships>"#

    private static let theme = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Acroback"><a:themeElements><a:clrScheme name="Acroback"><a:dk1><a:sysClr val="windowText" lastClr="000000"/></a:dk1><a:lt1><a:sysClr val="window" lastClr="FFFFFF"/></a:lt1><a:dk2><a:srgbClr val="1F1F1F"/></a:dk2><a:lt2><a:srgbClr val="EEEEEE"/></a:lt2><a:accent1><a:srgbClr val="4472C4"/></a:accent1><a:accent2><a:srgbClr val="ED7D31"/></a:accent2><a:accent3><a:srgbClr val="A5A5A5"/></a:accent3><a:accent4><a:srgbClr val="FFC000"/></a:accent4><a:accent5><a:srgbClr val="5B9BD5"/></a:accent5><a:accent6><a:srgbClr val="70AD47"/></a:accent6><a:hlink><a:srgbClr val="0563C1"/></a:hlink><a:folHlink><a:srgbClr val="954F72"/></a:folHlink></a:clrScheme><a:fontScheme name="Acroback"><a:majorFont><a:latin typeface="Arial"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Arial"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme><a:fmtScheme name="Acroback"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"><a:tint val="50000"/></a:schemeClr></a:solidFill><a:solidFill><a:schemeClr val="phClr"><a:shade val="50000"/></a:schemeClr></a:solidFill></a:fillStyleLst><a:lnStyleLst><a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln><a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"><a:tint val="95000"/></a:schemeClr></a:solidFill><a:solidFill><a:schemeClr val="phClr"><a:shade val="20000"/></a:schemeClr></a:solidFill></a:bgFillStyleLst></a:fmtScheme></a:themeElements><a:objectDefaults/><a:extraClrSchemeLst/></a:theme>"#

    private static func imageDimensions(_ data: Data) -> (width: Double, height: Double) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0 else { return (4, 3) }
        return (width, height)
    }
}
