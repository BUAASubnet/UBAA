//! 直接按十进制数字移动小数点，避免经浮点数转换丢失精度。

#[derive(Clone, Copy)]
pub(super) enum Scale {
    /// 有符号金额，最多两位小数。
    Cents,
    /// 非负读数，允许科学计数法，按指定位数四舍五入。
    Round(u8),
}

pub(super) enum DecimalError {
    Format,
    OutOfRange,
}

pub(super) fn scaled(text: &str, scale: Scale) -> Result<i64, DecimalError> {
    use DecimalError::{Format, OutOfRange};
    let (mantissa, places, negative) = match scale {
        Scale::Cents => (
            text.strip_prefix('-').unwrap_or(text),
            2,
            text.starts_with('-'),
        ),
        Scale::Round(decimals) => {
            if text.starts_with(['-', '+']) {
                return Err(Format);
            }
            let (mantissa, exponent) = match text.split_once(['e', 'E']) {
                Some((base, exp)) => (
                    base,
                    exp.parse::<i32>()
                        .ok()
                        .filter(|n| (-30..=30).contains(n))
                        .ok_or(OutOfRange)?,
                ),
                None => (text, 0),
            };
            (mantissa, i64::from(exponent) + i64::from(decimals), false)
        }
    };
    let (whole, fraction) = mantissa.split_once('.').unwrap_or((mantissa, ""));
    if whole.is_empty()
        || matches!(scale, Scale::Cents) && fraction.len() > 2
        || !whole
            .bytes()
            .chain(fraction.bytes())
            .all(|b| b.is_ascii_digit())
    {
        return Err(Format);
    }

    // point 是缩放后小数点在连续数字中的位置，首个舍弃位决定是否进一。
    let point = i64::try_from(whole.len()).map_err(|_| OutOfRange)? + places;
    if point < 0 {
        return Ok(0);
    }
    let mut digits = whole.bytes().chain(fraction.bytes());
    let mut value = 0_i64;
    for _ in 0..point {
        let digit = digits.next().unwrap_or(b'0') - b'0';
        value = value
            .checked_mul(10)
            .and_then(|n| n.checked_add(i64::from(digit)))
            .ok_or(OutOfRange)?;
    }
    if digits.next().is_some_and(|digit| digit >= b'5') {
        value = value.checked_add(1).ok_or(OutOfRange)?;
    }
    Ok(if negative { -value } else { value })
}
