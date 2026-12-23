import Foundation

/// Sorts metadata fields into important / secondary / technical and spots AI traces.
/// Rules work on exiftool family-1 group names and tag names; values only matter for
/// AI detection and for "zeroed" dates that containers keep as mandatory fields.
enum FieldClassifier {
    struct Classification: Sendable, Equatable {
        let category: FieldCategory
        let priority: Int
        let isAI: Bool
    }

    /// Groups that are never shown (exiftool itself and file-system info like name/size/dates).
    static let ignoredGroups: Set<String> = ["ExifTool", "System"]

    /// Priority value of GPS/location fields (used to find them for the GPS-only preset).
    static let gpsPriority = 10

    static func isLocation(_ field: MetadataField) -> Bool {
        field.category == .important && field.priority == gpsPriority
    }

    // MARK: - Priorities inside "important"
    private enum Priority {
        static let ai = 0
        static let gps = 10
        static let date = 100
        static let device = 200
        static let serial = 250
        static let identifier = 270
        static let author = 300
        static let software = 400
        static let secondary = 1000
        static let technical = 2000
    }

    // MARK: - Rule tables (lowercased)

    private static let technicalGroupPrefixes = [
        "ICC", "File", "JFIF", "MPEG", "PNG-pHYs", "ZIP", "Adobe", "GIF",
        // HDR gain map and portrait depth map: numbers a screen or an editor needs, nothing personal.
        "MPF", "MPImage", "XMP-HDRGainMap", "XMP-hdrgm", "XMP-GContainer", "XMP-depthData", "XMP-depthBlurEffect", "XMP-apdi",
    ]

    private static let technicalNames: Set<String> = [
        "orientation", "xresolution", "yresolution", "resolutionunit", "ycbcrpositioning", "ycbcrsubsampling",
        "ycbcrcoefficients", "exifversion", "flashpixversion", "colorspace", "exifimagewidth", "exifimageheight",
        "componentsconfiguration", "interopindex", "interopversion", "compression", "thumbnailoffset",
        "thumbnaillength", "imagewidth", "imageheight", "bitspersample", "colorcomponents",
        "photometricinterpretation", "samplesperpixel", "planarconfiguration", "stripoffsets", "stripbytecounts",
        "rowsperstrip", "tileoffsets", "tilebytecounts", "tilewidth", "tilelength", "bitdepth", "colortype",
        "filter", "interlace", "gamma", "srgbrendering", "whitepoint", "primarychromaticities",
        "pixelsperunitx", "pixelsperunity", "pixelunits", "majorbrand", "minorversion", "compatiblebrands",
        "timescale", "duration", "preferredrate", "preferredvolume", "nexttrackid", "graphicsmode", "opcolor",
        "compressorid", "compressorname", "balance", "avgbitrate", "rotation", "imagesize", "megapixels",
        "segmentuid", "framerate", "maxdatarate", "framecount", "quality", "samplesize", "encoding",
        "numchannels", "samplerate", "avgbytespersec", "audiolayer", "audiobitrate", "channelmode", "msstereo",
        "intensitystereo", "copyrightflag", "originalmedia", "emphasis", "pdfversion", "linearized", "pagecount", "taggedpdf", "pagemode", "pagelayout",
        "colormode", "iccprofilename", "colorrepresentation", "pixelaspectratio", "exifbyteorder",
        "currentiptcdigest", "encodingprocess", "filetype", "filetypeextension", "mimetype",
        "applicationrecordversion", "codedcharacterset", "iptcdigest", "language", "languagecode",
        "displaywidth", "displayheight", "displayunit", "defaultduration", "lacing", "flagdefault", "flagforced",
        "flagenabled", "flaglacing", "chapterstimestart", "chapterstimeend", "muxingapp", "writingapp",
        "handler_name", "vendor_id", "bps", "number_of_frames", "number_of_bytes", "_statistics_tags",
        "major_brand", "minor_version", "compatible_brands", "lsmash", "id3size", "lameheader",
        "vbrscale", "xingframes", "xingbytes", "lamevbrquality", "lamequality", "lamemethod", "lamelowpassfilter",
        "lamebitrate", "lamestereomode", "imagelength", "subfiletype", "newsubfiletype", "fillorder",
        "sampleformat", "extrasamples", "predictor", "jpegtables", "subifds", "cfapattern", "cfarepeatpatterndim",
        "cfapattern2", "blacklevel", "whitelevel", "linearizationtable", "activearea", "defaultcroporigin",
        "defaultcropsize", "dngversion", "dngbackwardversion", "dngprivatedata", "bayergreensplit",
        "baselineexposure", "baselinenoise", "baselinesharpness", "linearresponselimit", "calibrationilluminant1",
        "calibrationilluminant2", "colormatrix1", "colormatrix2", "cameracalibration1", "cameracalibration2",
        "analogbalance", "asshotneutral", "asshotwhitexy", "forwardmatrix1", "forwardmatrix2",
        "noiseprofile", "opcodelist1", "opcodelist2", "opcodelist3", "bestqualityscale", "antialiasstrength",
        "samplesperpixel2", "pagenumber", "buffersize", "maxbitrate", "averagebitrate", "bitrate", "mediabox",
        "cropbox", "bleedbox", "trimbox", "artbox", "trackdefault", "trackforced", "trackenabled", "tracklacing",
        "codecdecodeall", "videopixelwidth", "videopixelheight", "audiosamplingfrequency", "audiochannels",
        "colorprofiles", "maxcontentlightlevel", "maxpicaveragelightlevel", "cleanaperture", "genprofilecompatibilityflags",
        "constraintindicatorflags", "averageframerate", "vp8version", "horizontalscale", "verticalscale",
        "alphapreprocessing", "alphafiltering", "alphacompression", "webp_flags", "extendedwebpflags",
        "audiocodec", "vendorid", "purchasefileformat", "layoutflags", "gpsversionid", "serialnumberformat",
        "audiochannellayout", "channellayout", "blocksizemin", "blocksizemax", "framesizemin", "framesizemax",
        "channels", "totalsamples", "md5signature", "opusversion", "outputgain", "numsampleframes",
        "vorbisversion", "nominalbitrate", "minimumbitrate", "maximumbitrate", "hdrheadroom", "hdrgain", "gainmapimage",
        "displayedunitsx", "displayedunitsy", "layercount", "videofieldorder", "alphaisused", "profilename",
        // Tracks of MP4 and MOV: frame geometry, links between tracks, codec settings.
        "cleanaperturedimensions", "productionaperturedimensions", "encodedpixelsdimensions", "cleanaperturewidth",
        "cleanapertureheight", "cleanapertureoffsetx", "cleanapertureoffsety", "gengraphicsmode", "genbalance",
        "genflags", "genmediaversion", "genopcolor", "extendedlanguagetag", "nullmediaheader", "metaformat", "metatype",
        "otherformat", "playbackframerate", "horizontalfieldofview", "stereoscopic3d", "avcconfiguration", "endianness",
        "highbitdepth", "twelvebit", "initialdelaysamples", "seqlevelidx0", "seqprofile", "seqtier0", "hintformat",
        "hinttrackversion", "maxpacketsize", "rtptimescale", "sequencenumberrandomoffset", "timestamprandomoffset",
        "itempropertyassociation", "alternateformattrack", "chapterlisttrackid", "closedcaptiontrack",
        "contentdescribes", "elementarystreamtrack", "forcedsubtitletrack", "non-primarysourcetrack", "subtitletrack",
        "syncronizedtrack", "transcripttrack", "audioattributes", "audioavgbitrate", "audiocodecinfo",
        "audiomaxbitrate", "audioprofileversion", "audiotrackid", "videoattributes", "videoavgbitrate",
        "videoavgframerate", "videomaxbitrate", "videomaxframerate", "videoprofileversion", "videosize", "videotrackid",
        "ambisonicchannelmap", "ambisonicchannelordering", "ambisonicchannels", "ambisonicnormalization",
        "ambisonicorder", "ambisonictype", "spatialaudioversion",
    ]

    private static let technicalPrefixes = [
        "hevc", "av1", "general", "chroma", "bitdepth", "numtemporal", "temporalid", "constantframerate",
        "minspatial", "parallelism", "lengthsize", "numberofparameter", "aux", "imagespatial", "imagepixel",
        "primaryitem", "metaimage", "mediadata", "mediaheader", "mediatimescale", "mediaduration",
        "medialanguage", "stream", "codec", "videoframe", "videocodec", "videoscan", "audioformat",
        "audiochannels", "audiobits", "audiosample", "audiovendor", "trackheader", "trackid", "tracklayer",
        "trackvolume", "trackduration", "tracknumber", "tracktype", "trackuid", "tracklanguage", "handler",
        "movieheader", "matrix", "preview", "poster", "selection", "currenttime", "ebml", "doctype", "timecode",
        "ycbcr", "strip", "tile", "interop", "exifimage", "pixel", "sourceimage", "colorprimaries",
        "transfercharacteristics", "matrixcoefficients", "videofullrange", "mpegaudio", "dng", "rawdata",
        "rawimage", "cr2cfa", "cr3", "nikoncapture"
    ]

    private static let gpsWords: Set<String> = [
        "city", "country", "countrycode", "country-primarylocationname", "country-primarylocationcode",
        "province-state", "state", "sub-location", "sublocation", "iso6709", "coordinates", "geolocation",
        "altitude", "latitude", "longitude"
    ]

    static let deviceNames: Set<String> = [
        "make", "model", "cameramodelname", "uniquecameramodel", "localizedcameramodel", "lensmodel", "lensmake",
        "lens", "lensid", "lensinfo", "lenstype", "lensspec", "lensspecification", "cameraid", "hostcomputer",
        "androidmodel", "androidmanufacturer", "androidversion", "cameratype", "devicemanufacturer", "devicemodel",
        "devicesettingdescription", "camera", "cameraname", "phonemodel", "manufacturer", "model_name"
    ]

    static let identifierNames: Set<String> = [
        "imageuniqueid", "documentid", "instanceid", "originaldocumentid", "derivedfromdocumentid",
        "derivedfrominstanceid", "derivedfromoriginaldocumentid", "contentidentifier", "mediagroupuuid",
        "burstuuid", "imageid", "uniqueid", "uuid", "sessionid"
    ]

    static let authorNames: Set<String> = [
        "artist", "author", "creator", "by-line", "byline", "writer", "copyright", "copyrightnotice", "rights",
        "credit", "owner", "ownername", "cameraownername", "lastmodifiedby", "company", "manager", "publisher",
        "contact", "xpauthor", "composer", "albumartist", "album_artist", "performer", "authorsposition",
        "by-linetitle", "userdata_aut", "usageterms", "webstatement", "people", "commentauthors", "revisionauthors",
        "templatepath", "lastauthor", "typist", "editor",
        "filepath", "lasteditor", "sharedusers", "scenarioauthors", "pivotrefreshedby", "printer", "changehistory",
        "sensitivitylabel", "linkedfiles", "sharepointproperties"
    ]

    static let softwareNames: Set<String> = [
        "software", "creatortool", "processingsoftware", "historysoftwareagent", "application", "appversion",
        "producer", "encoder", "encodedby", "encoded_by", "encodingsettings", "originatingprogram",
        "programversion", "xmptoolkit", "_statistics_writing_app", "applicationversion", "editingsoftware"
    ]

    static let aiNames: Set<String> = [
        "prompt", "workflow", "parameters", "negativeprompt", "negative_prompt", "sd-metadata", "sdmetadata",
        "dream", "invokeai_metadata", "invokeai_graph", "generation_data", "generationdata", "comfyui",
        "aigc", "ai_metadata", "aimetadata", "a1111", "comfy", "c2pa", "jumbf", "claimgenerator",
        "claim_generator", "aigeneratedcontent", "aiprompt", "aimodel", "digitalsourcetype"
    ]

    private static let aiGroupPrefixes = ["JUMBF", "C2PA", "CBOR", "JUMD"]

    private static let aiValueRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"trainedalgorithmicmedia|algorithmicmedia|stable[ -]?diffusion|midjourney|dall[-·]?e\b|adobe firefly|comfyui|novelai|invokeai|automatic1111|made with ai|ai[- ]generated|generated (?:by|with) ai|negative prompt|\bsampler: |cfg scale|\bsdxl\b|\bflux[ .-]?[12]\b|openai|chatgpt|google ai|contentcredentials|content credentials|\bc2pa\b|class_type|nano[ -]?banana|seedream|qwen[ -]?image|gpt[ -]?image|\bimagen[ -]?[2-5]\b|\bsora[ -]?2\b|\bveo[ -]?[2-5]\b|\bkling[ -]?(?:ai|[1-4])|ideogram(?:\.ai|[ -]?[1-4])|hunyuan|\bwan[ -]?2\.\d|\bz[ -]image\b|leonardo\.ai|recraft(?:\.ai|[ -]?v\d)|grok imagine|seedance|runwayml"#,
        options: [.caseInsensitive]
    )

    // MARK: - Classification

    /// RAW files keep everything needed to develop them (camera model, maker notes, settings):
    /// those count as technical; identifying data (GPS, dates, serials, owner, software, IDs,
    /// descriptions, XMP/IPTC) stays informative.
    static func classify(group: String, name: String, value: String, isRaw: Bool) -> Classification {
        let base = classify(group: group, name: name, value: value)
        guard isRaw, !base.isAI else { return base }
        let technical = Classification(category: .technical, priority: Priority.technical, isAI: false)
        let lname = name.lowercased()
        // Nikon encrypts white-balance/lens data with the serial number and shutter count: they are
        // decoding keys, changing them changes the picture.
        if group == "Nikon", lname == "serialnumber" || lname == "shuttercount" { return technical }
        // CR3 timed-metadata track (CTMD): part of the RAW container, not writable.
        if group.hasPrefix("Track"), lname == "timestamp" { return technical }
        switch base.category {
        case .important:
            return base.priority == Priority.device
                ? Classification(category: .technical, priority: Priority.technical, isAI: false)
                : base
        case .secondary:
            let descriptive: Set<String> = ["imagedescription", "usercomment", "xpcomment", "comment", "title", "description",
                                            "keywords", "subject", "headline", "caption-abstract", "rating", "label"]
            if descriptive.contains(lname) || group.hasPrefix("XMP") || group == "IPTC" || group == "Photoshop" {
                return base
            }
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        case .technical:
            return base
        }
    }

    static func classify(group: String, name: String, value: String) -> Classification {
        let lname = name.lowercased()

        if isAI(group: group, lname: lname, value: value) {
            return Classification(category: .important, priority: Priority.ai, isAI: true)
        }
        if lname == "comment" || lname == "usercomment" || lname == "xpcomment" {
            return Classification(category: .secondary, priority: Priority.secondary, isAI: false)
        }
        // Settings and empty values that carry no information.
        if (lname == "rating" && value.trimmingCharacters(in: .whitespaces) == "0") || lname == "worldtimelocation" {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        // Mandatory codec header of FLAC/Ogg/Opus: names the encoder library, cannot be removed.
        if group == "Vorbis", lname == "vendor" {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        // SVG root attributes are drawing setup (size, viewBox, ids, namespaces), except descriptions.
        if group == "SVG", !["title", "desc", "description", "aria-label", "aria-description"].contains(lname) {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        // Name of Apple's or Adobe's XMP library, the same for everyone.
        if lname == "xmptoolkit", value.hasPrefix("XMP Core") {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        // Muxer stamp without a version ("Lavf"): mandatory in Matroska, carries no information.
        if ["encoder", "writingapp", "muxingapp", "encodedby", "software"].contains(lname),
           ["lavf", "lavc"].contains(value.trimmingCharacters(in: .whitespaces).lowercased()) {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        if technicalGroupPrefixes.contains(where: { group.hasPrefix($0) }) {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        if technicalNames.contains(lname) {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        if group == "GPS" || lname.hasPrefix("gps") || lname.contains("location") || gpsWords.contains(lname) {
            return Classification(category: .important, priority: Priority.gps, isAI: false)
        }
        // Neutral values written by the cleaner where maker notes do not allow deletion.
        if (lname == "timezone" && ["+00:00", "00:00", "+0:00"].contains(value.trimmingCharacters(in: .whitespaces)))
            || (lname == "timezonecity" && value.lowercased() == "n/a") {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        if isDate(lname) {
            if isZeroDate(value) {
                return Classification(category: .technical, priority: Priority.technical, isAI: false)
            }
            return Classification(category: .important, priority: Priority.date, isAI: false)
        }
        if lname.contains("serial") {
            // Maker-note serials cannot be deleted, only zeroed: a zero serial carries no information.
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.allSatisfy({ $0 == "0" }) {
                return Classification(category: .technical, priority: Priority.technical, isAI: false)
            }
            return Classification(category: .important, priority: Priority.serial, isAI: false)
        }
        if deviceNames.contains(lname) {
            return Classification(category: .important, priority: Priority.device, isAI: false)
        }
        if identifierNames.contains(lname) {
            return Classification(category: .important, priority: Priority.identifier, isAI: false)
        }
        if authorNames.contains(lname) || lname.hasPrefix("creatorcontact") || lname.hasPrefix("creatoraddress")
            || lname.hasPrefix("owner") || lname.contains("copyright") {
            return Classification(category: .important, priority: Priority.author, isAI: false)
        }
        if softwareNames.contains(lname) {
            return Classification(category: .important, priority: Priority.software, isAI: false)
        }
        if technicalPrefixes.contains(where: { lname.hasPrefix($0) }) {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        // Formats that are only converted: their own tables of sizes and codecs. Dates, names, devices and
        // software were found above; texts written by a person stay informative.
        if structuralGroups.contains(where: { group.hasPrefix($0) }), !descriptiveNames.contains(lname) {
            return Classification(category: .technical, priority: Priority.technical, isAI: false)
        }
        return Classification(category: .secondary, priority: Priority.secondary, isAI: false)
    }

    private static let structuralGroups = ["Flash", "M2TS", "MXF", "ASF", "AAC", "Theora", "Jpeg2000", "PCX", "OpenEXR", "AC3", "DV", "Real"]

    private static let descriptiveNames: Set<String> = [
        "title", "description", "comment", "subject", "keywords", "caption", "genre", "album", "category", "notes", "lyrics",
        "annotation", "headline", "label", "name", "clipname", "essencetitle", "event",
    ]

    static func isAI(group: String, lname: String, value: String) -> Bool {
        if aiGroupPrefixes.contains(where: { group.uppercased().hasPrefix($0) }) { return true }
        if lname == "digitalsourcetype" {
            return value.lowercased().contains("algorithmic")
        }
        if aiNames.contains(lname) { return true }
        guard let regex = aiValueRegex, !value.isEmpty else { return false }
        // Only scan the beginning of very large values (workflows can be hundreds of KB).
        let sample = value.count > 200_000 ? String(value.prefix(200_000)) : value
        return regex.firstMatch(in: sample, range: NSRange(sample.startIndex..., in: sample)) != nil
    }

    static func isDate(_ lname: String) -> Bool {
        if lname.contains("date") { return true }
        if lname.hasPrefix("offsettime") || lname.hasPrefix("timezone") { return true }
        return ["timecreated", "timestamp", "creation_time", "datetime", "_statistics_writing_date_utc", "year"].contains(lname)
    }

    /// QuickTime keeps mandatory date fields; after cleaning they are zero.
    static func isZeroDate(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("0000:00:00") || trimmed.hasPrefix("1904:01:01 00:00:00")
            || trimmed.hasPrefix("1970:01:01 00:00:00") || trimmed.hasPrefix("1904-01-01")
            || trimmed.hasPrefix("1970-01-01T00:00:00")
    }
}
