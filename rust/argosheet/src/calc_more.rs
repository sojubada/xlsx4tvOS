//! 나중에 더한 함수들. 여기에도 없으면 `missing` 을 켜서, 그 칸은 파일에 있던 값을 그대로 쓴다.
use super::*;

/// 여러 칸으로 퍼지는 함수. 칸에 바로 쓰면 퍼뜨리지 못하므로 파일의 값을 지킨다(다른 함수 안에서는 계산한다).
pub(super) const SPILL: [&str; 6] = ["FILTER", "SORT", "UNIQUE", "SEQUENCE", "TRANSPOSE", "SORTBY"];

fn grid(rows: Vec<Vec<Value>>) -> Result<Value, CalcErr> {
    if rows.is_empty() { Err(CalcErr::Na) } else { Ok(Value::Array(rows)) }
}

impl<'a> Evaluator<'a> {
    fn n(&mut self, c: CellAddr, a: &[Expr], i: usize) -> Result<f64, CalcErr> {
        match a.get(i) {
            None => Err(CalcErr::Value),
            Some(e) => self.eval_scalar(c, e).coerce_num(),
        }
    }
    fn nd(&mut self, c: CellAddr, a: &[Expr], i: usize, d: f64) -> Result<f64, CalcErr> {
        match a.get(i) {
            None | Some(Expr::EmptyArg) => Ok(d),
            Some(e) => self.eval_scalar(c, e).coerce_num(),
        }
    }
    fn s(&mut self, c: CellAddr, a: &[Expr], i: usize) -> Result<String, CalcErr> {
        match a.get(i) {
            None => Err(CalcErr::Value),
            Some(e) => self.eval_scalar(c, e).coerce_str(),
        }
    }
    fn rows_of(&mut self, c: CellAddr, e: &Expr) -> Result<Vec<Vec<Value>>, CalcErr> {
        match self.eval_expr(c, e) {
            Value::Err(e) => Err(e),
            Value::Ref(r) => {
                let w = (r.end_col - r.start_col + 1) as usize;
                Ok(self.flatten_value(Value::Ref(r)).chunks(w).map(|x| x.to_vec()).collect())
            }
            Value::Array(a) => Ok(a),
            v => Ok(vec![vec![v]]),
        }
    }
    fn all_nums(&mut self, c: CellAddr, a: &[Expr]) -> Result<Vec<f64>, CalcErr> {
        let mut out = Vec::new();
        for e in a {
            for v in self.eval_range_flat(c, e)? {
                match v {
                    Value::Num(n) => out.push(n),
                    Value::Err(e) => return Err(e),
                    _ => {}
                }
            }
        }
        Ok(out)
    }

    pub(super) fn more_funcs(&mut self, c: CellAddr, name: &str, a: &[Expr]) -> Result<Value, CalcErr> {
        let num = |v: f64| if v.is_finite() { Ok(Value::Num(v)) } else { Err(CalcErr::Num) };
        let one = |f: fn(f64) -> f64, v: f64| {
            let r = f(v);
            if r.is_finite() { Ok(Value::Num(r)) } else { Err(CalcErr::Num) }
        };
        match name {
            "SIN" => { let v = self.n(c, a, 0)?; one(f64::sin, v) }
            "COS" => { let v = self.n(c, a, 0)?; one(f64::cos, v) }
            "TAN" => { let v = self.n(c, a, 0)?; one(f64::tan, v) }
            "ASIN" => { let v = self.n(c, a, 0)?; one(f64::asin, v) }
            "ACOS" => { let v = self.n(c, a, 0)?; one(f64::acos, v) }
            "ATAN" => { let v = self.n(c, a, 0)?; one(f64::atan, v) }
            "SINH" => { let v = self.n(c, a, 0)?; one(f64::sinh, v) }
            "COSH" => { let v = self.n(c, a, 0)?; one(f64::cosh, v) }
            "TANH" => { let v = self.n(c, a, 0)?; one(f64::tanh, v) }
            "DEGREES" => { let v = self.n(c, a, 0)?; one(f64::to_degrees, v) }
            "RADIANS" => { let v = self.n(c, a, 0)?; one(f64::to_radians, v) }
            "ATAN2" => {
                let (x, y) = (self.n(c, a, 0)?, self.n(c, a, 1)?);
                if x == 0.0 && y == 0.0 { Err(CalcErr::Div0) } else { num(y.atan2(x)) }
            }
            "SUMSQ" => { let l = self.all_nums(c, a)?; num(l.iter().map(|x| x * x).sum()) }
            "EVEN" | "ODD" => {
                let v = self.n(c, a, 0)?;
                let up = v.abs().ceil();
                let want = if name == "EVEN" { 0.0 } else { 1.0 };
                let r = if up % 2.0 == want { up } else { up + 1.0 };
                num(if v < 0.0 { -r } else { r })
            }
            "ISEVEN" | "ISODD" => { let v = self.n(c, a, 0)?.trunc().abs() % 2.0; Ok(Value::Bool((v == 0.0) == (name == "ISEVEN"))) }
            "ISNONTEXT" => {
                let v = match a.first() { Some(e) => self.eval_scalar(c, e), None => return Err(CalcErr::Value) };
                Ok(Value::Bool(!matches!(v, Value::Str(_))))
            }
            "ISFORMULA" => match a.first().map(|e| self.eval_expr(c, e)) {
                Some(Value::Ref(r)) => Ok(Value::Bool(self.ast_map.contains_key(&CellAddr { sheet: r.sheet_idx, row: r.start_row, col: r.start_col }))),
                _ => Err(CalcErr::Value),
            },
            "QUOTIENT" => { let (x, y) = (self.n(c, a, 0)?, self.n(c, a, 1)?); if y == 0.0 { Err(CalcErr::Div0) } else { num((x / y).trunc()) } }
            "GCD" | "LCM" => {
                let l = self.all_nums(c, a)?;
                if l.iter().any(|x| *x < 0.0 || *x > 9e15) { return Err(CalcErr::Num); }
                fn g(a: u64, b: u64) -> u64 { if b == 0 { a } else { g(b, a % b) } }
                let mut it = l.iter().map(|x| x.trunc() as u64);
                let f = it.next().ok_or(CalcErr::Value)?;
                let r = it.try_fold(f, |p, q| if name == "GCD" { Some(g(p, q)) } else if p == 0 || q == 0 { Some(0) } else { (p / g(p, q)).checked_mul(q) });
                r.map(|v| Value::Num(v as f64)).ok_or(CalcErr::Num)
            }
            "FACT" => { let v = self.n(c, a, 0)?.trunc(); if !(0.0..=170.0).contains(&v) { Err(CalcErr::Num) } else { num((1..=v as u64).fold(1.0, |p, q| p * q as f64)) } }
            "COMBIN" | "PERMUT" => {
                let (n, k) = (self.n(c, a, 0)?.trunc(), self.n(c, a, 1)?.trunc());
                if n < 0.0 || k < 0.0 || k > n || k > 100_000.0 { return Err(CalcErr::Num); }
                let mut r = 1.0;
                for i in 0..k as u64 { r *= n - i as f64; if name == "COMBIN" { r /= i as f64 + 1.0 } }
                num(if name == "COMBIN" { r.round() } else { r })
            }
            "AVERAGEIFS" => {
                if a.len() < 3 || a.len() % 2 == 0 { return Err(CalcErr::Value); }
                let vals = self.eval_range_flat(c, &a[0])?;
                let mut keep = vec![true; vals.len()];
                for p in (1..a.len()).step_by(2) {
                    let col = self.eval_range_flat(c, &a[p])?;
                    if col.len() != vals.len() { return Err(CalcErr::Value); }
                    let m = CriteriaMatcher::parse(&self.eval_scalar(c, &a[p + 1]));
                    for (k, v) in keep.iter_mut().zip(&col) { *k = *k && m.matches(v) }
                }
                let l: Vec<f64> = vals.iter().zip(&keep).filter_map(|(v, k)| if let (Value::Num(n), true) = (v, *k) { Some(*n) } else { None }).collect();
                if l.is_empty() { Err(CalcErr::Div0) } else { num(l.iter().sum::<f64>() / l.len() as f64) }
            }
            "GEOMEAN" | "HARMEAN" => {
                let l = self.all_nums(c, a)?;
                if l.is_empty() || l.iter().any(|x| *x <= 0.0) { return Err(CalcErr::Num); }
                let n = l.len() as f64;
                num(if name == "GEOMEAN" { (l.iter().map(|x| x.ln()).sum::<f64>() / n).exp() } else { n / l.iter().map(|x| 1.0 / x).sum::<f64>() })
            }
            "AVEDEV" | "DEVSQ" => {
                let l = self.all_nums(c, a)?;
                if l.is_empty() { return Err(CalcErr::Num); }
                let m = l.iter().sum::<f64>() / l.len() as f64;
                num(if name == "AVEDEV" { l.iter().map(|x| (x - m).abs()).sum::<f64>() / l.len() as f64 } else { l.iter().map(|x| (x - m) * (x - m)).sum() })
            }
            "MODE" | "MODE.SNGL" => {
                let l = self.all_nums(c, a)?;
                let mut best = (1usize, None);
                for (i, x) in l.iter().enumerate() {
                    if l[..i].contains(x) { continue; }
                    let n = l.iter().filter(|y| *y == x).count();
                    if n > best.0 { best = (n, Some(*x)) }
                }
                best.1.map(Value::Num).ok_or(CalcErr::Na)
            }
            "RANK.AVG" => {
                let v = self.n(c, a, 0)?;
                let l = self.all_nums(c, &a[1..2.min(a.len())])?;
                let asc = self.nd(c, a, 2, 0.0)? != 0.0;
                let same = l.iter().filter(|x| **x == v).count();
                if same == 0 { return Err(CalcErr::Na); }
                let before = l.iter().filter(|x| if asc { **x < v } else { **x > v }).count();
                num(before as f64 + (same as f64 + 1.0) / 2.0)
            }
            "TRIMMEAN" => {
                let mut l = self.all_nums(c, &a[..1.min(a.len())])?;
                let p = self.n(c, a, 1)?;
                if l.is_empty() || !(0.0..1.0).contains(&p) { return Err(CalcErr::Num); }
                l.sort_by(|x, y| x.total_cmp(y));
                let k = (l.len() as f64 * p / 2.0 + 1e-9).floor() as usize;
                let m = &l[k..l.len() - k];
                num(m.iter().sum::<f64>() / m.len() as f64)
            }
            "FV" | "PV" => {
                let (r, n, pmt, x, t) = (self.n(c, a, 0)?, self.n(c, a, 1)?, self.nd(c, a, 2, 0.0)?, self.nd(c, a, 3, 0.0)?, self.nd(c, a, 4, 0.0)?);
                let t = if t != 0.0 { 1.0 } else { 0.0 };
                let k = (1.0 + r).powf(n);
                let ann = if r == 0.0 { n } else { (k - 1.0) / r * (1.0 + r * t) };
                num(if name == "FV" { -(x * k + pmt * ann) } else { -(x + pmt * ann) / k })
            }
            "NPER" => {
                let (r, pmt, pv, fv, t) = (self.n(c, a, 0)?, self.n(c, a, 1)?, self.n(c, a, 2)?, self.nd(c, a, 3, 0.0)?, self.nd(c, a, 4, 0.0)?);
                if r == 0.0 { return if pmt == 0.0 { Err(CalcErr::Num) } else { num(-(pv + fv) / pmt) }; }
                let z = pmt * (1.0 + r * if t != 0.0 { 1.0 } else { 0.0 }) / r;
                num(((z - fv) / (z + pv)).ln() / (1.0 + r).ln())
            }
            "RATE" => {
                let (n, pmt, pv, fv, t, g) = (self.n(c, a, 0)?, self.n(c, a, 1)?, self.n(c, a, 2)?, self.nd(c, a, 3, 0.0)?, self.nd(c, a, 4, 0.0)?, self.nd(c, a, 5, 0.1)?);
                let t = if t != 0.0 { 1.0 } else { 0.0 };
                let f = |r: f64| if r.abs() < 1e-12 { pv + pmt * n + fv } else { let k = (1.0 + r).powf(n); pv * k + pmt * (1.0 + r * t) * (k - 1.0) / r + fv };
                let (mut x, mut y) = (g, g * 1.1 + 0.001);
                for _ in 0..100 {
                    let (p, q) = (f(x), f(y));
                    if (q - p).abs() < 1e-300 { break; }
                    let z = y - q * (y - x) / (q - p);
                    x = y; y = z;
                    if !y.is_finite() || y <= -1.0 { return Err(CalcErr::Num); }
                    if (y - x).abs() < 1e-10 { return num(y); }
                }
                Err(CalcErr::Num)
            }
            "EFFECT" => { let (r, n) = (self.n(c, a, 0)?, self.n(c, a, 1)?.trunc()); if r <= 0.0 || n < 1.0 { Err(CalcErr::Num) } else { num((1.0 + r / n).powf(n) - 1.0) } }
            "NOMINAL" => { let (r, n) = (self.n(c, a, 0)?, self.n(c, a, 1)?.trunc()); if r <= 0.0 || n < 1.0 { Err(CalcErr::Num) } else { num(((1.0 + r).powf(1.0 / n) - 1.0) * n) } }
            "CLEAN" => { let s = self.s(c, a, 0)?; Ok(Value::Str(s.chars().filter(|x| !x.is_control()).collect())) }
            "UNICHAR" => { let v = self.n(c, a, 0)?; char::from_u32(v as u32).filter(|x| *x != '\0').map(|x| Value::Str(x.to_string())).ok_or(CalcErr::Value) }
            "UNICODE" => { let s = self.s(c, a, 0)?; s.chars().next().map(|x| Value::Num(x as u32 as f64)).ok_or(CalcErr::Value) }
            "LENB" => { let s = self.s(c, a, 0)?; num(s.chars().map(|x| if (x as u32) < 0x80 { 1.0 } else { 2.0 }).sum()) }
            "TEXTBEFORE" | "TEXTAFTER" => {
                let (s, d) = (self.s(c, a, 0)?, self.s(c, a, 1)?);
                let k = self.nd(c, a, 2, 1.0)?.trunc() as i64;
                if d.is_empty() || k == 0 { return Err(CalcErr::Value); }
                let at: Vec<usize> = s.match_indices(&d).map(|x| x.0).collect();
                let i = if k > 0 { k - 1 } else { at.len() as i64 + k };
                let p = *at.get(usize::try_from(i).map_err(|_| CalcErr::Na)?).ok_or(CalcErr::Na)?;
                Ok(Value::Str(if name == "TEXTBEFORE" { s[..p].to_string() } else { s[p + d.len()..].to_string() }))
            }
            "ISOWEEKNUM" => {
                let d = self.n(c, a, 0)?.trunc();
                // 그 주의 목요일이 있는 해의 몇 번째 주인가. 1900-01-01(1) 은 엑셀에서 일요일로 센다.
                let th = d - ((d + 5.0) % 7.0) + 3.0;
                let y = self.eval_function(c, "YEAR", &[Expr::Num(th)]).coerce_num()?;
                let j = self.eval_function(c, "DATE", &[Expr::Num(y), Expr::Num(1.0), Expr::Num(1.0)]).coerce_num()?;
                num(((th - j) / 7.0).floor() + 1.0)
            }
            "DAYS360" | "YEARFRAC" => {
                let (p, q) = (self.n(c, a, 0)?.trunc(), self.n(c, a, 1)?.trunc());
                let basis = if name == "YEARFRAC" { self.nd(c, a, 2, 0.0)? as i32 } else { 0 };
                let (p, q, sign) = if name == "YEARFRAC" && p > q { (q, p, 1.0) } else { (p, q, 1.0) };
                match basis {
                    0 | 4 => {
                        let mut v = [0.0; 6];
                        for (k, (f, x)) in [("YEAR", p), ("MONTH", p), ("DAY", p), ("YEAR", q), ("MONTH", q), ("DAY", q)].iter().enumerate() {
                            v[k] = self.eval_function(c, f, &[Expr::Num(*x)]).coerce_num()?;
                        }
                        let euro = basis == 4 || (name == "DAYS360" && self.nd(c, a, 2, 0.0)? != 0.0);
                        let d1 = if v[2] >= 31.0 { 30.0 } else { v[2] };
                        let d2 = if v[5] >= 31.0 && (euro || d1 >= 30.0) { 30.0 } else { v[5] };
                        let n = (v[3] - v[0]) * 360.0 + (v[4] - v[1]) * 30.0 + d2 - d1;
                        num(sign * if name == "DAYS360" { n } else { n / 360.0 })
                    }
                    2 => num((q - p) / 360.0),
                    3 => num((q - p) / 365.0),
                    _ => { self.missing = true; Err(CalcErr::Name) }
                }
            }
            "INDIRECT" => {
                let s = self.s(c, a, 0)?;
                if a.len() > 1 && self.n(c, a, 1)? == 0.0 { self.missing = true; return Err(CalcErr::Name); }
                match FormulaParser::parse_str(&s) {
                    Ok(e @ Expr::RefOrName { .. }) | Ok(e @ Expr::Binary { .. }) => match self.eval_expr(c, &e) {
                        v @ (Value::Ref(_) | Value::Union(_)) => Ok(v),
                        Value::Err(e) => Err(e),
                        _ => Err(CalcErr::Ref),
                    },
                    _ => Err(CalcErr::Ref),
                }
            }
            "XLOOKUP" | "XMATCH" => {
                let look = name == "XLOOKUP";
                if a.len() < if look { 3 } else { 2 } { return Err(CalcErr::Value); }
                let key = self.eval_scalar(c, &a[0]);
                if let Value::Err(e) = key { return Err(e); }
                let keys = self.eval_range_flat(c, &a[1])?;
                let o = if look { 4 } else { 2 };
                let (mode, dir) = (self.nd(c, a, o, 0.0)? as i32, self.nd(c, a, o + 1, 1.0)? as i32);
                let eq = |v: &Value| -> bool {
                    match (&key, v) {
                        (Value::Num(x), Value::Num(y)) => x == y,
                        (Value::Bool(x), Value::Bool(y)) => x == y,
                        (Value::Str(x), Value::Str(y)) => if mode == 2 { wildcard_match_ci(x, y) } else { x.to_lowercase() == y.to_lowercase() },
                        (Value::Blank, Value::Blank) => true,
                        _ => false,
                    }
                };
                let same_kind = |v: &Value| matches!((&key, v), (Value::Num(_), Value::Num(_)) | (Value::Str(_), Value::Str(_)));
                let mut hit = if dir < 0 { keys.iter().rposition(eq) } else { keys.iter().position(eq) };
                if hit.is_none() && (mode == -1 || mode == 1) {
                    let want = if mode < 0 { Ordering::Less } else { Ordering::Greater };
                    for (i, v) in keys.iter().enumerate() {
                        if !same_kind(v) || excel_compare_values(v, &key) != want { continue; }
                        if hit.map_or(true, |h: usize| excel_compare_values(v, &keys[h]) == want.reverse()) { hit = Some(i) }
                    }
                }
                match hit {
                    Some(i) if !look => num(i as f64 + 1.0),
                    Some(i) => {
                        let r = self.rows_of(c, &a[2])?;
                        if r.len() == keys.len() { grid(vec![r[i].clone()]) }
                        else if r.first().map_or(false, |x| x.len() == keys.len()) { grid(r.iter().map(|x| vec![x[i].clone()]).collect()) }
                        else { Err(CalcErr::Value) }
                    }
                    None if look && a.len() > 3 && !matches!(a[3], Expr::EmptyArg) => Ok(self.eval_scalar(c, &a[3])),
                    None => Err(CalcErr::Na),
                }
            }
            "FILTER" => {
                let (rows, keep) = (self.rows_of(c, a.first().ok_or(CalcErr::Value)?)?, self.rows_of(c, a.get(1).ok_or(CalcErr::Value)?)?);
                let yes = |v: &Value| v.coerce_num().map(|x| x != 0.0).unwrap_or(false);
                let out: Vec<Vec<Value>> = if keep.len() == rows.len() && keep[0].len() == 1 {
                    rows.into_iter().zip(&keep).filter(|(_, k)| yes(&k[0])).map(|x| x.0).collect()
                } else if keep.len() == 1 && keep[0].len() == rows[0].len() {
                    rows.into_iter().map(|r| r.into_iter().zip(&keep[0]).filter(|(_, k)| yes(k)).map(|x| x.0).collect::<Vec<_>>()).filter(|r| !r.is_empty()).collect()
                } else { return Err(CalcErr::Value) };
                if out.is_empty() { if a.len() > 2 { Ok(self.eval_scalar(c, &a[2])) } else { Err(CalcErr::Value) } } else { grid(out) }
            }
            "SORT" => {
                let mut rows = self.rows_of(c, a.first().ok_or(CalcErr::Value)?)?;
                let (i, desc) = (self.nd(c, a, 1, 1.0)? as usize, self.nd(c, a, 2, 1.0)? < 0.0);
                if i < 1 || i > rows[0].len() { return Err(CalcErr::Value); }
                rows.sort_by(|x, y| { let o = excel_compare_values(&x[i - 1], &y[i - 1]); if desc { o.reverse() } else { o } });
                grid(rows)
            }
            "UNIQUE" => {
                let rows = self.rows_of(c, a.first().ok_or(CalcErr::Value)?)?;
                let mut out: Vec<Vec<Value>> = Vec::new();
                for r in rows { if !out.iter().any(|o| o.iter().zip(&r).all(|(p, q)| excel_compare_values(p, q) == Ordering::Equal)) { out.push(r) } }
                grid(out)
            }
            "SEQUENCE" => {
                let (r, k, s, d) = (self.n(c, a, 0)? as usize, self.nd(c, a, 1, 1.0)? as usize, self.nd(c, a, 2, 1.0)?, self.nd(c, a, 3, 1.0)?);
                if r == 0 || k == 0 || r.saturating_mul(k) > 1_000_000 { return Err(CalcErr::Value); }
                grid((0..r).map(|i| (0..k).map(|j| Value::Num(s + d * (i * k + j) as f64)).collect()).collect())
            }
            "TRANSPOSE" => {
                let rows = self.rows_of(c, a.first().ok_or(CalcErr::Value)?)?;
                grid((0..rows[0].len()).map(|j| rows.iter().map(|r| r[j].clone()).collect()).collect())
            }
            _ => { self.missing = true; Err(CalcErr::Name) }
        }
    }
}
