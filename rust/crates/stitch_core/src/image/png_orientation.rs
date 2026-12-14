//! Read PNG eXIf orientation even when the chunk follows the image data.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

use image::metadata::Orientation;

use crate::error::{StitchError, StitchResult};

const PNG_SIGNATURE: [u8; 8] = [137, 80, 78, 71, 13, 10, 26, 10];
const CHUNK_HEADER_BYTES: u64 = 8;
const CHUNK_CRC_BYTES: u64 = 4;
const TIFF_HEADER_BYTES: u32 = 8;
const TIFF_ENTRY_BYTES: u32 = 12;
const ORIENTATION_TAG: u16 = 0x0112;
const TIFF_SHORT_TYPE: u16 = 3;

pub(super) fn read_orientation(path: &Path) -> StitchResult<Option<Orientation>> {
    let mut file = File::open(path).map_err(|error| StitchError::Decode(error.to_string()))?;
    let file_length = file
        .metadata()
        .map_err(|error| StitchError::Decode(error.to_string()))?
        .len();
    let mut signature = [0; PNG_SIGNATURE.len()];
    file.read_exact(&mut signature)
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    if signature != PNG_SIGNATURE {
        return Err(StitchError::Decode("PNG 签名无效".into()));
    }
    scan_chunks(&mut file, file_length)
}

fn scan_chunks(file: &mut File, file_length: u64) -> StitchResult<Option<Orientation>> {
    let mut chunk_start = PNG_SIGNATURE.len() as u64;
    while chunk_start < file_length {
        let (chunk_type, data_start, chunk_end, data_length) =
            read_chunk_header(file, chunk_start, file_length)?;
        if &chunk_type == b"eXIf" {
            return read_tiff_orientation(file, data_start, data_length);
        }
        if &chunk_type == b"IEND" {
            return Ok(None);
        }
        chunk_start = chunk_end;
    }
    Err(StitchError::Decode("PNG 缺少 IEND 块".into()))
}

fn read_chunk_header(
    file: &mut File,
    chunk_start: u64,
    file_length: u64,
) -> StitchResult<([u8; 4], u64, u64, u32)> {
    let header_end = chunk_start
        .checked_add(CHUNK_HEADER_BYTES)
        .ok_or_else(|| StitchError::Decode("PNG 块位置溢出".into()))?;
    if header_end > file_length {
        return Err(StitchError::Decode("PNG 块头部被截断".into()));
    }
    file.seek(SeekFrom::Start(chunk_start))
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    let mut header = [0; CHUNK_HEADER_BYTES as usize];
    file.read_exact(&mut header)
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    let data_length = u32::from_be_bytes(header[..4].try_into().unwrap());
    let data_start = header_end;
    let chunk_end = data_start
        .checked_add(u64::from(data_length))
        .and_then(|end| end.checked_add(CHUNK_CRC_BYTES))
        .ok_or_else(|| StitchError::Decode("PNG 块长度溢出".into()))?;
    if chunk_end > file_length {
        return Err(StitchError::Decode("PNG 块数据被截断".into()));
    }
    let chunk_type = header[4..8].try_into().unwrap();
    Ok((chunk_type, data_start, chunk_end, data_length))
}

fn read_tiff_orientation(
    file: &mut File,
    data_start: u64,
    data_length: u32,
) -> StitchResult<Option<Orientation>> {
    let Some(header) = read_exif_bytes(file, data_start, data_length, 0, 8)? else {
        return Ok(None);
    };
    let little_endian = match &header[..4] {
        [0x49, 0x49, 42, 0] => true,
        [0x4D, 0x4D, 0, 42] => false,
        _ => return Ok(None),
    };
    let directory_offset = read_u32(&header[4..8], little_endian);
    if directory_offset < TIFF_HEADER_BYTES {
        return Ok(None);
    }
    let Some(entry_count_bytes) =
        read_exif_bytes(file, data_start, data_length, directory_offset, 2)?
    else {
        return Ok(None);
    };
    let entry_count = read_u16(&entry_count_bytes, little_endian);
    for index in 0..u32::from(entry_count) {
        let Some(entry_offset) = directory_offset
            .checked_add(2)
            .and_then(|offset| offset.checked_add(index.checked_mul(TIFF_ENTRY_BYTES)?))
        else {
            return Ok(None);
        };
        let Some(entry) = read_exif_bytes(file, data_start, data_length, entry_offset, 12)? else {
            return Ok(None);
        };
        let tag = read_u16(&entry[0..2], little_endian);
        let value_type = read_u16(&entry[2..4], little_endian);
        let value_count = read_u32(&entry[4..8], little_endian);
        if tag == ORIENTATION_TAG && value_type == TIFF_SHORT_TYPE && value_count == 1 {
            let value = read_u16(&entry[8..10], little_endian).min(u16::from(u8::MAX));
            return Ok(Orientation::from_exif(value as u8));
        }
    }
    Ok(None)
}

fn read_exif_bytes(
    file: &mut File,
    data_start: u64,
    data_length: u32,
    offset: u32,
    length: usize,
) -> StitchResult<Option<Vec<u8>>> {
    let Some(end) = offset.checked_add(length as u32) else {
        return Ok(None);
    };
    if end > data_length {
        return Ok(None);
    }
    let Some(position) = data_start.checked_add(u64::from(offset)) else {
        return Ok(None);
    };
    file.seek(SeekFrom::Start(position))
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    let mut bytes = vec![0; length];
    file.read_exact(&mut bytes)
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    Ok(Some(bytes))
}

fn read_u16(bytes: &[u8], little_endian: bool) -> u16 {
    let pair = [bytes[0], bytes[1]];
    if little_endian {
        u16::from_le_bytes(pair)
    } else {
        u16::from_be_bytes(pair)
    }
}

fn read_u32(bytes: &[u8], little_endian: bool) -> u32 {
    let value = [bytes[0], bytes[1], bytes[2], bytes[3]];
    if little_endian {
        u32::from_le_bytes(value)
    } else {
        u32::from_be_bytes(value)
    }
}
