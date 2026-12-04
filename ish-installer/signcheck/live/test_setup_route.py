"""Offline Setup source, target isolation and private handoff regressions."""
import copy
import os
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import run
from mirsa_ashell import update
from mirsa_ashell.errors import BoundaryError
from test_install_integrity import metadata, TEST_TEAM

class SetupRoute(unittest.TestCase):
    def test_generic_setup_update_preserves_exact_bundle(self):
        for team in (TEST_TEAM,"Z9Y8X7W6V5","0123456789"):
            for bundle in (update.SETUP_SOURCE,update.SETUP_SOURCE+"."+team):
                state=metadata(bundle,team);state["target_kind"]="setup"
                before=copy.deepcopy(state);plan=update.plan(state)
                self.assertEqual(before,state)
                update.selected_team(plan,team)
                self.assertEqual(plan["bundle"],bundle)
                self.assertEqual(update.mapping(plan,list(update.source_ids(plan))),
                    {update.SETUP_SOURCE:bundle,update.SETUP_SOURCE+".liveactivity":bundle+".liveactivity",
                     update.FRAMEWORK:update.FRAMEWORK})
                for ident in plan["components"]:
                    update.profile_bundle(plan,ident)

    def test_verified_absence_only_and_cross_target_refused(self):
        for target in ("setup","mirsa"):
            state={"udid":"A"*40,"catalog_complete":True,"target_kind":target,"apps":{}}
            plan=update.plan(state);update.selected_team(plan,TEST_TEAM)
            self.assertEqual(plan["bundle"],update.source_for(plan)+"."+TEST_TEAM)
            for malformed in (False,None,1,"true"):
                bad=dict(state,catalog_complete=malformed)
                with self.assertRaises(BoundaryError):update.plan(bad)
        for bundle in (update.SOURCE,update.SOURCE+"."+TEST_TEAM,update.SETUP_SOURCE+".short",
                       update.SETUP_SOURCE+"."+TEST_TEAM+".extra","unrelated.app"):
            state=metadata(bundle);state["target_kind"]="setup"
            with self.subTest(bundle=bundle),self.assertRaises(BoundaryError):update.plan(state)
        for target in (None,False,[],{},"other"):
            with self.assertRaises(BoundaryError):update.source_for({"target_kind":target})

    def test_setup_exact_input_and_cross_route_pins(self):
        root=Path(__file__).parent
        update.verify_input(root/"mirsa-setup-unsigned.ipa","setup")
        for name,kind in (("mirsa-setup-unsigned.ipa","mirsa"),("mirsa-update-unsigned.ipa","setup")):
            with self.assertRaises(BoundaryError):update.verify_input(root/name,kind)

    def test_handoff_minimal_secret_allowlist_and_one_hour(self):
        spd={"adsid":"synthetic","GsIdmsToken":"synthetic","sk":b"synthetic","c":b"synthetic",
             "password":"MUST NOT LEAVE","unexpected":{"secret":"MUST NOT LEAVE"}}
        data=run.setup_session_handoff("fixture@example.invalid",spd,"synthetic",TEST_TEAM,
                                       update.SETUP_SOURCE,b"certificate",now=1000)
        self.assertEqual(set(data),{"schema","recipient_bundle","created_at","expires_at","apple_session"})
        self.assertEqual((data["created_at"],data["expires_at"]),(1000,4600))
        self.assertEqual(set(data["apple_session"]),{"email","spd","token","team","certificate"})
        self.assertEqual(set(data["apple_session"]["spd"]),{"adsid","GsIdmsToken","sk","c"})
        self.assertNotIn(b"MUST NOT LEAVE",plistlib.dumps(data))
        self.assertNotIn("pairing_record",data) # added only by native helper from validated pairing
        for bundle in (update.SOURCE,"other.app"):
            with self.assertRaises(BoundaryError):
                run.setup_session_handoff("fixture@example.invalid",spd,"synthetic",TEST_TEAM,bundle,b"cert")
        with self.assertRaises(BoundaryError):
            run.setup_session_handoff("fixture@example.invalid",{},"synthetic",TEST_TEAM,update.SETUP_SOURCE,b"cert")

    def test_atomic_handoff_failure_and_symlink_preserve_old_state(self):
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/"session-for-mirsa.plist";path.write_bytes(b"old")
            def fail():raise ValueError("synthetic encoding failure")
            with self.assertRaises(ValueError):run.write_session_handoff(path,fail)
            self.assertEqual(path.read_bytes(),b"old")
            link=Path(directory)/"link";link.symlink_to(path)
            with self.assertRaises(BoundaryError):run.write_session_handoff(link,lambda:b"new")
            self.assertEqual(path.read_bytes(),b"old")
            self.assertEqual(sorted(p.name for p in Path(directory).iterdir()),["link","session-for-mirsa.plist"])

    def test_setup_mode_uses_distinct_source_without_mutating_main_constants(self):
        original=(update.SOURCE,update.SOURCE_IDS)
        with patch.object(run,"SETUP_MODE",True):
            self.assertEqual(run.selected_input().name,"mirsa-setup-unsigned.ipa")
            with patch.object(run,"verify_payload") as old:run.verify_selected_payload();old.assert_not_called()
        self.assertEqual(original,(update.SOURCE,update.SOURCE_IDS))

if __name__=="__main__":unittest.main()
