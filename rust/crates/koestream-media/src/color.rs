#[cfg(not(target_os = "android"))]
use yuvutils_rs::{
    rgba_to_yuv_nv12, yuv_nv12_to_rgba, YuvBiPlanarImage, YuvBiPlanarImageMut, YuvConversionMode,
    YuvRange, YuvStandardMatrix,
};

use crate::error::MediaError;
use crate::types::Rotation;

/// SIMD-accelerated NV12 -> RGBA32 conversion (AVX2/SSE/NEON via `yuvutils-rs`).
/// On Android, delegates to the scalar baseline since hardware MediaCodec handles video.
pub fn nv12_to_rgba_simd(
    y_plane: &[u8],
    y_stride: u32,
    uv_plane: &[u8],
    uv_stride: u32,
    width: u32,
    height: u32,
    dst_rgba: &mut [u8],
) -> Result<(), MediaError> {
    #[cfg(target_os = "android")]
    {
        return nv12_to_rgba_scalar(
            y_plane, y_stride, uv_plane, uv_stride, width, height, dst_rgba,
        );
    }
    #[cfg(not(target_os = "android"))]
    {
        let rgba_stride = width * 4;
        let needed = (rgba_stride * height) as usize;
        if dst_rgba.len() < needed {
            return Err(MediaError::BufferTooSmall {
                expected: needed,
                actual: dst_rgba.len(),
            });
        }

        let img = YuvBiPlanarImage {
            y_plane,
            y_stride,
            uv_plane,
            uv_stride,
            width,
            height,
        };

        yuv_nv12_to_rgba(
            &img,
            dst_rgba,
            rgba_stride,
            YuvRange::Limited,
            YuvStandardMatrix::Bt709,
            YuvConversionMode::Balanced,
        )
        .map_err(|e| MediaError::ColorConversionError(format!("nv12_to_rgba_simd failed: {e:?}")))
    }
}

/// Scalar pure-Rust NV12 -> RGBA32 baseline (BT.709 limited range) for tests and benchmarks.
pub fn nv12_to_rgba_scalar(
    y_plane: &[u8],
    y_stride: u32,
    uv_plane: &[u8],
    uv_stride: u32,
    width: u32,
    height: u32,
    dst_rgba: &mut [u8],
) -> Result<(), MediaError> {
    let w = width as usize;
    let h = height as usize;
    let ys = y_stride as usize;
    let uvs = uv_stride as usize;
    let needed = w * h * 4;
    if dst_rgba.len() < needed {
        return Err(MediaError::BufferTooSmall {
            expected: needed,
            actual: dst_rgba.len(),
        });
    }

    for y in 0..h {
        let y_row = &y_plane[y * ys..];
        let uv_row = &uv_plane[(y / 2) * uvs..];
        let dst_row = &mut dst_rgba[y * w * 4..(y + 1) * w * 4];
        for x in 0..w {
            let yv = (i32::from(y_row[x]) - 16).max(0);
            let u = i32::from(uv_row[x & !1]) - 128;
            let v = i32::from(uv_row[(x & !1) + 1]) - 128;

            // BT.709 limited-range integer matrix (>> 8).
            let c = 298 * yv;
            let r = (c + 459 * v + 128) >> 8;
            let g = (c - 55 * u - 136 * v + 128) >> 8;
            let b = (c + 541 * u + 128) >> 8;

            let idx = x * 4;
            dst_row[idx] = r.clamp(0, 255) as u8;
            dst_row[idx + 1] = g.clamp(0, 255) as u8;
            dst_row[idx + 2] = b.clamp(0, 255) as u8;
            dst_row[idx + 3] = 255;
        }
    }
    Ok(())
}

/// Converts RGBA32 -> YUYV (4:2:2 packed) for Linux `v4l2loopback` virtual cameras.
pub fn rgba_to_yuyv_simd(
    rgba: &[u8],
    width: u32,
    height: u32,
    dst_yuyv: &mut [u8],
) -> Result<(), MediaError> {
    let w = width as usize;
    let h = height as usize;
    if !w.is_multiple_of(2) {
        return Err(MediaError::ColorConversionError(
            "YUYV requires an even width".into(),
        ));
    }
    let src_needed = w * h * 4;
    let dst_needed = w * h * 2;
    if rgba.len() < src_needed {
        return Err(MediaError::BufferTooSmall {
            expected: src_needed,
            actual: rgba.len(),
        });
    }
    if dst_yuyv.len() < dst_needed {
        return Err(MediaError::BufferTooSmall {
            expected: dst_needed,
            actual: dst_yuyv.len(),
        });
    }

    for y in 0..h {
        let srow = &rgba[y * w * 4..(y + 1) * w * 4];
        let drow = &mut dst_yuyv[y * w * 2..(y + 1) * w * 2];
        for x in (0..w).step_by(2) {
            let p0 = &srow[x * 4..x * 4 + 4];
            let p1 = &srow[(x + 1) * 4..(x + 1) * 4 + 4];

            let (r0, g0, b0) = (i32::from(p0[0]), i32::from(p0[1]), i32::from(p0[2]));
            let (r1, g1, b1) = (i32::from(p1[0]), i32::from(p1[1]), i32::from(p1[2]));

            let y0 = (((66 * r0 + 129 * g0 + 25 * b0 + 128) >> 8) + 16).clamp(0, 255) as u8;
            let y1 = (((66 * r1 + 129 * g1 + 25 * b1 + 128) >> 8) + 16).clamp(0, 255) as u8;

            let r_avg = (r0 + r1) >> 1;
            let g_avg = (g0 + g1) >> 1;
            let b_avg = (b0 + b1) >> 1;
            let u =
                (((-38 * r_avg - 74 * g_avg + 112 * b_avg + 128) >> 8) + 128).clamp(0, 255) as u8;
            let v =
                (((112 * r_avg - 94 * g_avg - 18 * b_avg + 128) >> 8) + 128).clamp(0, 255) as u8;

            let d = x * 2;
            drow[d] = y0;
            drow[d + 1] = u;
            drow[d + 2] = y1;
            drow[d + 3] = v;
        }
    }
    Ok(())
}

/// SIMD-accelerated RGBA32 -> NV12 conversion via `yuvutils-rs`.
/// On Android, uses a compact safe scalar BT.709 limited-range fallback.
pub fn rgba_to_nv12_simd(
    rgba: &[u8],
    width: u32,
    height: u32,
    dst_y: &mut [u8],
    dst_uv: &mut [u8],
) -> Result<(), MediaError> {
    #[cfg(target_os = "android")]
    {
        let w = width as usize;
        let h = height as usize;
        let rgba_needed = w * h * 4;
        let y_needed = w * h;
        let uv_needed = w * h.div_ceil(2);
        if rgba.len() < rgba_needed {
            return Err(MediaError::BufferTooSmall {
                expected: rgba_needed,
                actual: rgba.len(),
            });
        }
        if dst_y.len() < y_needed {
            return Err(MediaError::BufferTooSmall {
                expected: y_needed,
                actual: dst_y.len(),
            });
        }
        if dst_uv.len() < uv_needed {
            return Err(MediaError::BufferTooSmall {
                expected: uv_needed,
                actual: dst_uv.len(),
            });
        }
        for y in 0..h {
            let srow = &rgba[y * w * 4..(y + 1) * w * 4];
            let yrow = &mut dst_y[y * w..(y + 1) * w];
            for x in 0..w {
                let p = &srow[x * 4..x * 4 + 4];
                let (r, g, b) = (i32::from(p[0]), i32::from(p[1]), i32::from(p[2]));
                yrow[x] = (((47 * r + 157 * g + 16 * b + 128) >> 8) + 16).clamp(16, 235) as u8;
            }
            if y.is_multiple_of(2) {
                let uv_row = &mut dst_uv[(y / 2) * w..(y / 2 + 1) * w];
                for x in (0..w).step_by(2) {
                    let p = &srow[x * 4..x * 4 + 4];
                    let (r, g, b) = (i32::from(p[0]), i32::from(p[1]), i32::from(p[2]));
                    let u = (((-26 * r - 87 * g + 112 * b + 128) >> 8) + 128).clamp(16, 240) as u8;
                    let v = (((112 * r - 102 * g - 10 * b + 128) >> 8) + 128).clamp(16, 240) as u8;
                    uv_row[x] = u;
                    if x + 1 < w {
                        uv_row[x + 1] = v;
                    }
                }
            }
        }
        return Ok(());
    }
    #[cfg(not(target_os = "android"))]
    {
        let mut out_img = YuvBiPlanarImageMut {
            y_plane: yuvutils_rs::BufferStoreMut::Borrowed(dst_y),
            y_stride: width,
            uv_plane: yuvutils_rs::BufferStoreMut::Borrowed(dst_uv),
            uv_stride: width,
            width,
            height,
        };

        rgba_to_yuv_nv12(
            &mut out_img,
            rgba,
            width * 4,
            YuvRange::Limited,
            YuvStandardMatrix::Bt709,
            YuvConversionMode::Balanced,
        )
        .map_err(|e| MediaError::ColorConversionError(format!("rgba_to_nv12_simd failed: {e:?}")))
    }
}

/// Applies quarter-turn rotation and optional horizontal mirroring to an RGBA32 buffer.
pub fn transform_rgba(
    src: &[u8],
    width: u32,
    height: u32,
    rotation: Rotation,
    mirror_horizontal: bool,
    dst: &mut [u8],
) -> Result<(u32, u32), MediaError> {
    let w = width as usize;
    let h = height as usize;
    let needed = w * h * 4;
    if src.len() < needed {
        return Err(MediaError::BufferTooSmall {
            expected: needed,
            actual: src.len(),
        });
    }
    if dst.len() < needed {
        return Err(MediaError::BufferTooSmall {
            expected: needed,
            actual: dst.len(),
        });
    }

    let (out_w, out_h) = match rotation {
        Rotation::Deg90 | Rotation::Deg270 => (h, w),
        Rotation::Deg0 | Rotation::Deg180 => (w, h),
    };

    for y in 0..h {
        for x in 0..w {
            let sx = if mirror_horizontal { w - 1 - x } else { x };
            let (dx, dy) = match rotation {
                Rotation::Deg0 => (sx, y),
                Rotation::Deg90 => (h - 1 - y, sx),
                Rotation::Deg180 => (w - 1 - sx, h - 1 - y),
                Rotation::Deg270 => (y, w - 1 - sx),
            };
            let s_idx = (y * w + x) * 4;
            let d_idx = (dy * out_w + dx) * 4;
            dst[d_idx..d_idx + 4].copy_from_slice(&src[s_idx..s_idx + 4]);
        }
    }

    Ok((out_w as u32, out_h as u32))
}

/// Aspect-preserving nearest-neighbor RGBA32 downscaler for throttled UI previews.
pub fn downscale_rgba_nearest(
    src: &[u8],
    src_w: u32,
    src_h: u32,
    max_w: u32,
    max_h: u32,
    dst: &mut Vec<u8>,
) -> Result<(u32, u32), MediaError> {
    if src_w == 0 || src_h == 0 || max_w == 0 || max_h == 0 {
        return Err(MediaError::ColorConversionError(
            "zero image dimension".into(),
        ));
    }
    let src_needed = (src_w * src_h * 4) as usize;
    if src.len() < src_needed {
        return Err(MediaError::BufferTooSmall {
            expected: src_needed,
            actual: src.len(),
        });
    }

    let (dst_w, dst_h) = if src_w <= max_w && src_h <= max_h {
        (src_w, src_h)
    } else {
        let scale = (max_w as f64 / src_w as f64).min(max_h as f64 / src_h as f64);
        (
            ((src_w as f64 * scale).round() as u32).max(1),
            ((src_h as f64 * scale).round() as u32).max(1),
        )
    };

    let dst_needed = (dst_w * dst_h * 4) as usize;
    dst.resize(dst_needed, 0);

    if dst_w == src_w && dst_h == src_h {
        dst.copy_from_slice(&src[..dst_needed]);
        return Ok((dst_w, dst_h));
    }

    let sw = src_w as usize;
    let sh = src_h as usize;
    let dw = dst_w as usize;
    let dh = dst_h as usize;

    for y in 0..dh {
        let sy = y * sh / dh;
        for x in 0..dw {
            let sx = x * sw / dw;
            let s_idx = (sy * sw + sx) * 4;
            let d_idx = (y * dw + x) * 4;
            dst[d_idx..d_idx + 4].copy_from_slice(&src[s_idx..s_idx + 4]);
        }
    }

    Ok((dst_w, dst_h))
}
