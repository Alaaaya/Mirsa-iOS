use std::collections::BTreeMap;

use apple_codesign_quick::{
    BundleSigningSettings, ProvisioningProfile, RustCryptoCmsSigner, sign_bundle,
};

use plist::Dictionary;
use rootcause::prelude::*;
use tracing::warn;

use crate::{
    dev::{app_ids::Profile, teams::DeveloperTeam},
    sideload::{
        application::{Application, SpecialApp},
        cert_identity::CertificateIdentity,
    },
};

/// Hook receives only this bundle's selected profile and proposed entitlements.
pub type IdentityPlanner<'a> = dyn Fn(&str, &ProvisioningProfile, &Dictionary) -> Result<Dictionary, Report> + Send + Sync + 'a;

pub async fn sign<F, Fut>(
    app: &mut Application,
    cert_identity: &CertificateIdentity,
    main_provisioning_profile: &Profile,
    all_profiles: &mut Vec<(String, Profile, Dictionary)>,
    special: &Option<SpecialApp>,
    team: &DeveloperTeam,
    progress_callback: Option<F>,
    identity_planner: Option<&IdentityPlanner<'_>>,
) -> Result<(), Report>
where
    F: Fn(f32) -> Fut,
    Fut: Future<Output = ()>,
{
    let profile = ProvisioningProfile::parse(main_provisioning_profile.encoded_profile.as_ref())?;
    let certificate_chain = cert_identity.profile_to_certificate_chain(&profile)?;

    let signer = RustCryptoCmsSigner::new(
        cert_identity.private_key.clone(),
        cert_identity.certificate.clone(),
        certificate_chain,
    );
    if let Some(callback) = &progress_callback {
        callback(0.4).await;
    }

    let mut entitlements = profile.entitlements().clone();
    if matches!(
        special,
        Some(SpecialApp::SideStoreLc) | Some(SpecialApp::LiveContainer)
    ) {
        let mut keychain_access = vec![plist::Value::String(format!(
            "{}.com.kdt.livecontainer.shared",
            team.team_id
        ))];

        for number in 1..128 {
            keychain_access.push(plist::Value::String(format!(
                "{}.com.kdt.livecontainer.shared.{}",
                team.team_id, number
            )));
        }

        entitlements.insert(
            "keychain-access-groups".to_string(),
            plist::Value::Array(keychain_access.clone()),
        );

        let liveprocess_profile = all_profiles
            .iter_mut()
            .find(|(bundle_id, _, _)| bundle_id.ends_with("LiveProcess"));
        if let Some((_, _, liveprocess_entitlements)) = liveprocess_profile {
            liveprocess_entitlements.insert(
                "keychain-access-groups".to_string(),
                plist::Value::Array(keychain_access),
            );
        } else {
            warn!("Could not find LiveProcess profile");
        }
    }

    if let Some(planner) = identity_planner {
        entitlements = planner(&app.main_bundle_id()?, &profile, &entitlements)?;
        for (bundle_id, data, entitlements) in all_profiles.iter_mut() {
            let selected = ProvisioningProfile::parse(data.encoded_profile.as_ref())?;
            *entitlements = planner(bundle_id, &selected, entitlements)?;
        }
    }

    if identity_planner.is_some() {
        let mut planned = std::collections::BTreeSet::new();
        planned.insert(app.main_bundle_id()?);
        for (id, _, _) in all_profiles.iter() {
            if !planned.insert(id.clone()) {
                return Err(report!("Identity coverage stopped: duplicate selected profile identity."));
            }
        }
        // Before sign_bundle: no Watch/AppClips/deep/unknown nested bundle may
        // receive fallback empty entitlements without an individually checked profile.
        super::identity_coverage::validate(&app.bundle.bundle_dir, &planned)?;
    }

    let mut settings = BundleSigningSettings::new(&team.team_id, entitlements, Some(&signer));
    settings.embedded_mobileprovision = Some(main_provisioning_profile.encoded_profile.as_ref());

    settings.embedded_mobileprovisions_by_bundle_id = all_profiles
        .iter()
        .map(|(bundle_id, data, _)| (bundle_id.clone(), data.encoded_profile.as_ref()))
        .collect::<BTreeMap<_, _>>();
    settings.entitlements_by_bundle_id = all_profiles
        .iter()
        .map(|(bundle_id, _, entitlements)| (bundle_id.clone(), entitlements.clone()))
        .collect();

    if let Some(callback) = &progress_callback {
        callback(0.5).await;
    }

    Ok(sign_bundle(&app.bundle.bundle_dir, &settings)?)
}
