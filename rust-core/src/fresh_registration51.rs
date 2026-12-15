//! Canonical fresh-install identities. Installed/update identities never enter
//! this rebase: Lookup remains authoritative for updates and self renewal.
use std::collections::{BTreeMap, BTreeSet};

fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 200
        && id
            .split('.')
            .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-'))
}
pub(super) fn mapping(
    fresh: bool,
    main: &str,
    ids: &[String],
    team: &str,
) -> Result<BTreeMap<String, String>, String> {
    if team.is_empty() || !team.bytes().all(|b| b.is_ascii_alphanumeric()) {
        return Err("تعذر تحديد فريق الحساب المحدد. سجّل الدخول واختر الفريق قبل التثبيت.".into());
    }
    if !valid_id(main)
        || !ids.iter().any(|id| id == main)
        || ids.iter().any(|id| !valid_id(id))
        || ids.iter().collect::<BTreeSet<_>>().len() != ids.len()
    {
        return Err("Fresh registration stopped: invalid or duplicate bundle identity.".into());
    }
    if !fresh {
        return Ok(ids.iter().map(|id| (id.clone(), id.clone())).collect());
    }
    let suffix = format!(".{team}");
    let base = main.strip_suffix(&suffix).unwrap_or(main);
    let target = format!("{base}{suffix}");
    if !valid_id(&target) {
        return Err(
            "Fresh registration stopped: suffixed main identity is invalid or too long.".into(),
        );
    }
    let mut result = BTreeMap::from([(main.to_owned(), target.clone())]);
    // Most-specific known parent wins for deep nested app/extension trees.
    // Accept mixed raw/canonical inputs, but never unrelated identifiers.
    let mut parents = vec![
        (main.to_owned(), target.clone()),
        (base.to_owned(), target.clone()),
        (target.clone(), target),
    ];
    let mut ordered = ids
        .iter()
        .filter(|id| id.as_str() != main)
        .collect::<Vec<_>>();
    ordered.sort_by_key(|id| (id.split('.').filter(|part| *part != team).count(), id.len()));
    for id in ordered {
        let stem = id.strip_suffix(&suffix).unwrap_or(id);
        let (old, new) = parents
            .iter()
            .filter(|(old, _)| stem == old || stem.starts_with(&format!("{old}.")))
            .max_by_key(|(old, _)| old.len())
            .ok_or("Fresh registration stopped: nested bundle is outside the main identity.")?;
        let tail = &stem[old.len()..];
        let canonical = if tail.is_empty() {
            new.clone()
        } else {
            format!("{new}{tail}{suffix}")
        };
        if !valid_id(&canonical) || result.values().any(|v| v == &canonical) {
            return Err(
                "Fresh registration stopped: normalized bundle identities collide or are too long."
                    .into(),
            );
        }
        parents.push((stem.to_owned(), canonical.clone()));
        parents.push((id.clone(), canonical.clone()));
        // Already canonical parent spelling also owns any deeper raw children.
        parents.push((canonical.clone(), canonical.clone()));
        result.insert(id.clone(), canonical);
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn map(main: &str, ids: &[&str]) -> BTreeMap<String, String> {
        mapping(
            true,
            main,
            &ids.iter().map(|s| s.to_string()).collect::<Vec<_>>(),
            "TESTTEAM",
        )
        .unwrap()
    }
    #[test]
    fn raw_main_and_multiple_extensions_are_nested_and_suffixed() {
        let m = map(
            "com.example.app",
            &[
                "com.example.app",
                "com.example.app.share",
                "com.example.app.widget",
            ],
        );
        assert_eq!(m["com.example.app"], "com.example.app.TESTTEAM");
        assert_eq!(
            m["com.example.app.share"],
            "com.example.app.TESTTEAM.share.TESTTEAM"
        );
        assert_eq!(
            m["com.example.app.widget"],
            "com.example.app.TESTTEAM.widget.TESTTEAM"
        );
    }
    #[test]
    fn already_suffixed_and_repeated_normalization_are_unchanged() {
        let ids = [
            "com.example.app.TESTTEAM",
            "com.example.app.TESTTEAM.share.TESTTEAM",
        ];
        let m = map(ids[0], &ids);
        assert!(m.iter().all(|(old, new)| old == new));
        let raw = map(
            "com.example.app",
            &["com.example.app", "com.example.app.share"],
        );
        let values = raw.values().cloned().collect::<Vec<_>>();
        let twice = mapping(true, &raw["com.example.app"], &values, "TESTTEAM").unwrap();
        assert!(twice.iter().all(|(old, new)| old == new));
    }
    #[test]
    fn mixed_inputs_do_not_duplicate_suffix() {
        let m = map(
            "com.example.app.TESTTEAM",
            &[
                "com.example.app.TESTTEAM",
                "com.example.app.share.TESTTEAM",
                "com.example.app.TESTTEAM.widget",
            ],
        );
        assert_eq!(
            m["com.example.app.share.TESTTEAM"],
            "com.example.app.TESTTEAM.share.TESTTEAM"
        );
        assert_eq!(
            m["com.example.app.TESTTEAM.widget"],
            "com.example.app.TESTTEAM.widget.TESTTEAM"
        );
    }
    #[test]
    fn deep_children_keep_their_parent_prefix() {
        let m = map(
            "com.example.app",
            &[
                "com.example.app",
                "com.example.app.watch",
                "com.example.app.watch.extension",
            ],
        );
        assert_eq!(
            m["com.example.app.watch.extension"],
            "com.example.app.TESTTEAM.watch.TESTTEAM.extension.TESTTEAM"
        );
    }
    #[test]
    fn mixed_deep_parent_is_normalized_before_shorter_raw_child() {
        let m = map(
            "com.example.app",
            &[
                "com.example.app",
                "com.example.app.watch.TESTTEAM",
                "com.example.app.watch.ext",
                "com.example.app.TESTTEAM.share.TESTTEAM",
            ],
        );
        assert_eq!(
            m["com.example.app.watch.ext"],
            "com.example.app.TESTTEAM.watch.TESTTEAM.ext.TESTTEAM"
        );
        assert_eq!(
            m["com.example.app.TESTTEAM.share.TESTTEAM"],
            "com.example.app.TESTTEAM.share.TESTTEAM"
        );
        let values = m.values().cloned().collect::<Vec<_>>();
        let twice = mapping(true, &m["com.example.app"], &values, "TESTTEAM").unwrap();
        assert!(twice.iter().all(|(old, new)| old == new));
    }
    #[test]
    fn missing_or_invalid_team_fails_closed() {
        for team in ["", "BAD.TEAM", " TEAM", "*"] {
            assert!(mapping(true, "com.example.app", &["com.example.app".into()], team).is_err());
        }
    }
    #[test]
    fn update_and_self_renew_keep_exact_historical_ids() {
        for main in ["com.example.app", "com.example.app.LEGACY"] {
            let ids = vec![
                main.to_owned(),
                "com.example.historical.widget.LEGACY".into(),
            ];
            let m = mapping(false, main, &ids, "TESTTEAM").unwrap();
            assert!(m.iter().all(|(old, new)| old == new));
        }
    }
    #[test]
    fn malformed_unrelated_duplicate_and_colliding_children_fail() {
        for ids in [
            vec!["com.example.app".into(), "com.example.unrelated".into()],
            vec!["com.example.app".into(), "com.example.app".into()],
            vec![
                "com.example.app".into(),
                "com.example.app.x".into(),
                "com.example.app.x.TESTTEAM".into(),
            ],
        ] {
            assert!(mapping(true, "com.example.app", &ids, "TESTTEAM").is_err());
        }
    }
}
