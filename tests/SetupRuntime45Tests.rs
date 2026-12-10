#[cfg(test)] mod setup_tests {
    use super::*;
    const ID:&str="com.alaa.mirsa.TEAM";
    fn ent(id:&str)->Dictionary {
        let mut e=Dictionary::new();
        e.insert(APP.into(),format!("LEGACY.{id}").into());
        e.insert(TEAM.into(),"TEAM".into());
        e.insert(KEYCHAIN.into(),Value::Array(vec!["LEGACY.private".into()]));
        e.insert(GROUPS.into(),Value::Array(vec!["group.unchanged".into()]));e
    }
    fn entry(id:&str)->Value {
        let mut d=Dictionary::new();d.insert("CFBundleIdentifier".into(),id.into());
        d.insert("Entitlements".into(),ent(id).into());d.into()
    }
    fn fixture()->(BTreeSet<String>,HashMap<String,Value>){
        let child=format!("{ID}.widget");let mut main=entry(ID);
        let mut plugins=Dictionary::new();plugins.insert(child.clone(),entry(&child));
        main.as_dictionary_mut().unwrap().insert("PlugIns".into(),plugins.into());
        ([ID.to_owned(),child].into_iter().collect(),[(ID.into(),main)].into_iter().collect())
    }
    #[test] fn paired_existing_selects_update_and_preserves_actual_groups(){
        let(ids,apps)=fixture();assert_eq!(setup_route45::select(ID,&ids,Ok(&apps)).unwrap(),plan::Intent::UpdateInstall);
        for id in &ids {
            let observed=plan::ObservedNode{bundle_id:id,installed:installed(&apps,id,ID),lookup_succeeded:true};
            let mut proposed=ent(id);proposed.insert(APP.into(),format!("NEW.{id}").into());
            let old=ent(id);let result=plan::plan(plan::Intent::UpdateInstall,&observed,id,false,&proposed,&old,"TEAM").unwrap();
            assert_eq!(result,old);
        }
    }
    #[test] fn successful_absent_lookup_selects_fresh(){let(ids,_)=fixture();assert_eq!(setup_route45::select(ID,&ids,Ok(&HashMap::new())).unwrap(),plan::Intent::FreshInstall);}
    #[test] fn lookup_failure_never_selects_fresh(){let(ids,_)=fixture();assert!(setup_route45::select(ID,&ids,Err(())).is_err());}
    #[test] fn missing_groups_stop_before_signing(){for key in [KEYCHAIN,GROUPS]{let(ids,mut apps)=fixture();apps.get_mut(ID).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().remove(key);assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_err());}}
    #[test] fn malformed_groups_stop(){let(ids,mut apps)=fixture();apps.get_mut(ID).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().insert(KEYCHAIN.into(),"guessed".into());assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_err());}
    #[test] fn missing_plugins_uses_only_authoritative_main_identity(){let(ids,mut apps)=fixture();apps.get_mut(ID).unwrap().as_dictionary_mut().unwrap().remove("PlugIns");assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_ok());}
    #[test] fn candidate_inventory_need_not_equal_installed_inventory(){let(mut ids,apps)=fixture();ids.insert(format!("{ID}.extra"));assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_ok());let(ids,mut apps)=fixture();apps.get_mut(ID).unwrap().as_dictionary_mut().unwrap().insert("PlugIns".into(),Dictionary::new().into());assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_ok());}
    #[test] fn wrong_profile_does_not_fallback(){let(ids,apps)=fixture();assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_ok());let observed=plan::ObservedNode{bundle_id:ID,installed:apps.get(ID),lookup_succeeded:true};let mut wrong=ent(ID);wrong.insert(APP.into(),format!("NEW.{ID}").into());assert!(plan::plan(plan::Intent::UpdateInstall,&observed,ID,false,&wrong,&wrong,"TEAM").is_err());}
    #[test] fn wrong_team_stops_before_signing(){let(ids,mut apps)=fixture();apps.get_mut(ID).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().insert(TEAM.into(),"OTHER".into());assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_err());}
    #[test] fn orphaned_child_never_becomes_fresh(){let(ids,_)=fixture();let child=format!("{ID}.widget");let apps=[(child.clone(),entry(&child))].into_iter().collect();assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_err());}
    #[test] fn conflicting_duplicate_plugin_metadata_stops(){
        for key in [APP,TEAM,KEYCHAIN,GROUPS] {
            let(ids,mut apps)=fixture();let child=format!("{ID}.widget");let mut conflicting=entry(&child);
            let e=conflicting.as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
            e.insert(key.into(),if key==KEYCHAIN || key==GROUPS {Value::Array(vec!["other.group".into()])}else{"OTHER".into()});
            apps.insert(child,conflicting);assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_err());
        }
    }
    #[test] fn corroborated_duplicate_plugin_metadata_allowed(){let(ids,mut apps)=fixture();let child=format!("{ID}.widget");apps.insert(child.clone(),entry(&child));assert!(setup_route45::select(ID,&ids,Ok(&apps)).is_ok());}
    #[test] fn malformed_entitlements_are_not_repaired_by_valid_root_metadata() {
        for key in [APP, TEAM] {
            for malformed in [Value::Boolean(false), "".into(), "bad..identifier".into(), Value::Array(vec!["TEAM".into()])] {
                let (ids, mut apps) = fixture();
                let d = apps.get_mut(ID).unwrap().as_dictionary_mut().unwrap();
                d.insert("ApplicationIdentifier".into(), format!("LEGACY.{ID}").into());
                d.insert("TeamIdentifier".into(), "TEAM".into());
                d.get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().insert(key.into(), malformed);
                assert!(setup_route45::select(ID, &ids, Ok(&apps)).is_err(), "{key}");
            }
        }
    }
    #[test] fn malformed_or_conflicting_root_metadata_cannot_hide_behind_entitlements() {
        for key in ["ApplicationIdentifier", "TeamIdentifier"] {
            for malformed in [Value::Boolean(false), "".into(), "bad..identifier".into(),
                Value::Array(vec![]), Value::Array(vec!["TEAM".into(), "TEAM".into()]),
                Value::Array(vec![false.into()]), "CONFLICT".into()] {
                let (ids, mut apps) = fixture();
                apps.get_mut(ID).unwrap().as_dictionary_mut().unwrap().insert(key.into(), malformed);
                assert!(setup_route45::select(ID, &ids, Ok(&apps)).is_err(), "{key}");
            }
        }
    }
    #[test] fn valid_corroborating_root_metadata_is_allowed() {
        for team in [Value::String("TEAM".into()), Value::Array(vec!["TEAM".into()])] {
            let (ids, mut apps) = fixture();
            let d = apps.get_mut(ID).unwrap().as_dictionary_mut().unwrap();
            d.insert("ApplicationIdentifier".into(), format!("LEGACY.{ID}").into());
            d.insert("TeamIdentifier".into(), team);
            assert!(setup_route45::select(ID, &ids, Ok(&apps)).is_ok());
        }
    }

    #[test] fn live_main_with_reported_wildcard_keychain_and_no_nested_metadata_is_preserved() {
        let id = "com.alaa.mirsa.S72V3W2Y49";
        let child = format!("{id}.liveactivity");
        let mut e = Dictionary::new();
        e.insert(APP.into(), format!("S72V3W2Y49.{id}").into());
        e.insert(TEAM.into(), "S72V3W2Y49".into());
        e.insert(KEYCHAIN.into(), Value::Array(vec!["S72V3W2Y49.*".into()]));
        e.insert(GROUPS.into(), Value::Array(vec!["group.com.alaa.mirsa.S72V3W2Y49".into()]));
        let mut d = Dictionary::new(); d.insert("CFBundleIdentifier".into(), id.into());
        d.insert("Entitlements".into(), e.clone().into());
        let apps = [(id.into(), Value::Dictionary(d))].into_iter().collect();
        let ids = [id.into(), child].into_iter().collect();
        assert_eq!(setup_route45::select(id, &ids, Ok(&apps)).unwrap(), plan::Intent::UpdateInstall);
        let observed = plan::ObservedNode { bundle_id: id, installed: apps.get(id), lookup_succeeded: true };
        let out = plan::plan(plan::Intent::UpdateInstall, &observed, id, false, &e, &e, "S72V3W2Y49").unwrap();
        assert_eq!(out[KEYCHAIN], e[KEYCHAIN]); assert_eq!(out[GROUPS], e[GROUPS]);
        let mut malformed = e.clone(); malformed.insert(KEYCHAIN.into(), Value::Array(vec!["S72*bad".into()]));
        assert!(Identity::entitlements(&malformed).keychain.is_none());
        malformed = e.clone(); malformed.insert(GROUPS.into(), Value::Array(vec!["group.*".into()]));
        assert!(Identity::entitlements(&malformed).groups.is_none());
    }

}
