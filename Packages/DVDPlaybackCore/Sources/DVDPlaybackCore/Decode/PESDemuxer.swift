import Foundation

/// Extracts video and audio elementary stream data from MPEG-2 Program Stream
/// packs (2048-byte VOB sectors).  Each VOB sector is an MPEG-2 PS pack that
/// wraps PES packets.  The decoder expects raw elementary stream data, not the
/// full PS pack, so we strip the pack header and PES headers here.
struct PESDemuxer {

    struct DemuxResult {
        var videoData: Data?
        var audioData: Data?
        /// Nil when no PES header in the sector carried a timestamp.
        var videoPTS: Int64?
        var audioPTS: Int64?
        var subpictureData: Data?
        var subpicturePTS: Int64?
    }

    /// Demux a single 2048-byte VOB sector.
    /// Returns extracted video ES payload and/or audio ES payload.
    /// Only the audio track `audioStreamID` is returned. AC3 is 0x80-0x87, DTS 0x88-0x8F, LPCM
    /// 0xA0-0xA7 (with its 3-byte header) and MPEG 0xC0-0xC7.
    static func demux(sector: Data, audioStreamID: UInt8 = 0x80, subpictureStreamID: UInt8? = nil) -> DemuxResult {
        var result = DemuxResult()
        let count = sector.count
        guard count >= 14 else { return result }

        let base = sector.startIndex

        // ── Pack start code 0x000001BA ──
        guard sector[base]     == 0x00,
              sector[base + 1] == 0x00,
              sector[base + 2] == 0x01,
              sector[base + 3] == 0xBA else {
            return result
        }

        // Determine pack header length (MPEG-2 vs MPEG-1).
        let byte4 = sector[base + 4]
        var offset: Int
        if (byte4 & 0xC0) == 0x40 {
            // MPEG-2: 14 bytes base + stuffing bytes
            let stuffing = Int(sector[base + 13] & 0x07)
            offset = 14 + stuffing
        } else {
            // MPEG-1: 12 bytes
            offset = 12
        }

        // ── Iterate over PES packets ──
        while offset + 6 <= count {
            guard sector[base + offset]     == 0x00,
                  sector[base + offset + 1] == 0x00,
                  sector[base + offset + 2] == 0x01 else {
                break
            }

            let streamID  = sector[base + offset + 3]
            let pesLength = Int(sector[base + offset + 4]) << 8
                          | Int(sector[base + offset + 5])
            let pesStart  = offset + 6
            let pesEnd    = min(pesStart + pesLength, count)

            if streamID >= 0xE0, streamID <= 0xEF {
                // ── MPEG-2 video stream ──
                let (payload, pts) = extractPESPayload(
                    from: sector, pesDataStart: pesStart, pesDataEnd: pesEnd)
                if let payload, !payload.isEmpty {
                    result.videoData = (result.videoData ?? Data()) + payload
                    if result.videoPTS == nil { result.videoPTS = pts }
                }
            } else if streamID == audioStreamID, streamID >= 0xC0, streamID <= 0xDF {
                // ── MPEG audio stream ──
                let (payload, pts) = extractPESPayload(
                    from: sector, pesDataStart: pesStart, pesDataEnd: pesEnd)
                if let payload, !payload.isEmpty {
                    result.audioData = (result.audioData ?? Data()) + payload
                    if result.audioPTS == nil { result.audioPTS = pts }
                }
            } else if streamID == 0xBD {
                // ── Private stream 1 (AC3, DTS and LPCM audio, subpictures) ──
                let (payload, pts) = extractPrivateStream1(
                    from: sector, pesDataStart: pesStart, pesDataEnd: pesEnd,
                    audioStreamID: audioStreamID)
                if let payload, !payload.isEmpty {
                    result.audioData = (result.audioData ?? Data()) + payload
                    if result.audioPTS == nil { result.audioPTS = pts }
                } else if let subpictureStreamID {
                    // Same PES layout, but only the substream ID precedes the data.
                    let (payload, pts) = extractPESPayload(from: sector, pesDataStart: pesStart, pesDataEnd: pesEnd)
                    if let payload, payload.first == subpictureStreamID {
                        result.subpictureData = (result.subpictureData ?? Data()) + payload.dropFirst()
                        if result.subpicturePTS == nil { result.subpicturePTS = pts }
                    }
                }
            }
            // 0xBB (system header), 0xBE (padding), 0xBF (private stream 2 / NAV)
            // are silently skipped.

            offset = pesEnd
        }

        return result
    }

    // MARK: - PES payload extraction

    /// Strip the PES header from a video or audio PES packet and return the
    /// elementary-stream payload plus an optional PTS.
    private static func extractPESPayload(
        from data: Data,
        pesDataStart: Int,
        pesDataEnd: Int
    ) -> (Data?, Int64?) {
        let base = data.startIndex
        guard pesDataStart + 3 <= pesDataEnd else { return (nil, nil) }

        let flags1 = data[base + pesDataStart]

        // MPEG-2 PES: marker bits 10 in bits 7-6
        guard (flags1 & 0xC0) == 0x80 else {
            // Try MPEG-1 header format
            return extractMPEG1PESPayload(
                from: data, pesDataStart: pesDataStart, pesDataEnd: pesDataEnd)
        }

        let flags2        = data[base + pesDataStart + 1]
        let headerDataLen = Int(data[base + pesDataStart + 2])
        let payloadStart  = pesDataStart + 3 + headerDataLen
        guard payloadStart <= pesDataEnd else { return (nil, nil) }

        // PTS present when bits 7-6 of flags2 >= 0b10
        var pts: Int64?
        if (flags2 & 0xC0) >= 0x80,
           pesDataStart + 3 + 5 <= pesDataEnd {
            pts = parsePTS(from: data, offset: base + pesDataStart + 3)
        }

        let payload = data.subdata(
            in: (base + payloadStart)..<(base + pesDataEnd))
        return (payload, pts)
    }

    /// Extract audio payload from Private Stream 1.
    /// The first byte after the PES header is a sub-stream ID.
    private static func extractPrivateStream1(
        from data: Data,
        pesDataStart: Int,
        pesDataEnd: Int,
        audioStreamID: UInt8
    ) -> (Data?, Int64?) {
        let base = data.startIndex
        guard pesDataStart + 3 <= pesDataEnd else { return (nil, nil) }

        let flags1 = data[base + pesDataStart]
        guard (flags1 & 0xC0) == 0x80 else { return (nil, nil) }

        let flags2        = data[base + pesDataStart + 1]
        let headerDataLen = Int(data[base + pesDataStart + 2])
        let payloadStart  = pesDataStart + 3 + headerDataLen
        guard payloadStart + 1 <= pesDataEnd else { return (nil, nil) }

        var pts: Int64?
        if (flags2 & 0xC0) >= 0x80,
           pesDataStart + 3 + 5 <= pesDataEnd {
            pts = parsePTS(from: data, offset: base + pesDataStart + 3)
        }

        let subStreamID = data[base + payloadStart]

        if subStreamID == audioStreamID, subStreamID >= 0x80, subStreamID <= 0xA7 {
            // Skip: subStreamID (1) + frame-headers count (1) +
            //        first-access-unit pointer (2) = 4 bytes
            let audioStart = payloadStart + 4
            guard audioStart <= pesDataEnd else { return (nil, nil) }
            let payload = data.subdata(
                in: (base + audioStart)..<(base + pesDataEnd))
            return (payload, pts)
        }

        return (nil, nil)
    }

    // MARK: - PTS parsing

    /// Decode a 5-byte MPEG PTS field.
    private static func parsePTS(from data: Data, offset: Int) -> Int64 {
        let b0 = Int64(data[offset])
        let b1 = Int64(data[offset + 1])
        let b2 = Int64(data[offset + 2])
        let b3 = Int64(data[offset + 3])
        let b4 = Int64(data[offset + 4])

        return ((b0 >> 1) & 0x07) << 30
             | (b1 << 22)
             | ((b2 >> 1) << 15)
             | (b3 << 7)
             | (b4 >> 1)
    }

    // MARK: - MPEG-1 fallback

    /// Handle MPEG-1 PES headers (stuffing bytes, optional STD buffer, PTS).
    private static func extractMPEG1PESPayload(
        from data: Data,
        pesDataStart: Int,
        pesDataEnd: Int
    ) -> (Data?, Int64?) {
        let base = data.startIndex
        var pos = pesDataStart

        // Skip stuffing bytes (0xFF)
        while pos < pesDataEnd, data[base + pos] == 0xFF {
            pos += 1
        }
        guard pos < pesDataEnd else { return (nil, nil) }

        // STD buffer (01XXXXXX)
        if (data[base + pos] & 0xC0) == 0x40 {
            pos += 2
        }
        guard pos < pesDataEnd else { return (nil, nil) }

        var pts: Int64?
        let marker = data[base + pos]
        if (marker & 0xF0) == 0x20 {
            // PTS only (5 bytes)
            if pos + 5 <= pesDataEnd {
                pts = parsePTS(from: data, offset: base + pos)
            }
            pos += 5
        } else if (marker & 0xF0) == 0x30 {
            // PTS + DTS (10 bytes)
            if pos + 5 <= pesDataEnd {
                pts = parsePTS(from: data, offset: base + pos)
            }
            pos += 10
        } else if marker == 0x0F {
            // No PTS/DTS marker
            pos += 1
        }

        guard pos <= pesDataEnd else { return (nil, nil) }
        let payload = data.subdata(in: (base + pos)..<(base + pesDataEnd))
        return (payload, pts)
    }
}
