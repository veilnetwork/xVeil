# Default Flutter skips

The general run skipped 196 cases in 102 files. The last column identifies
supplemental runs of the corresponding file in the [P1 report](README.md).
A dash means no separate qualification of those skipped cases. Some are
child entry points or require a specific platform, fixture or external service.

| Test file | Skips | Supplemental run |
| --- | ---: | --- |
| `test/android_mesh_native_test.dart` | 1 | — |
| `test/android_room_native_test.dart` | 1 | — |
| `test/android_volunteer_native_test.dart` | 1 | — |
| `test/call_bitrate_adapter_test.dart` | 7 | Diagnostics |
| `test/content_datagram_lifetime_test.dart` | 1 | — |
| `test/e2e/application_clock_media_process_e2e_test.dart` | 1 | — |
| `test/e2e/application_group_call_media_clock_process_e2e_test.dart` | 3 | — |
| `test/e2e/call_journal_crash_writer_test.dart` | 1 | — |
| `test/e2e/call_route_return_process_e2e_test.dart` | 1 | Synthetic call |
| `test/e2e/call_signaling_reconnect_process_e2e_test.dart` | 1 | — |
| `test/e2e/contact_handshake_mailbox_process_e2e_test.dart` | 3 | — |
| `test/e2e/device_adoption_crash_e2e_test.dart` | 4 | — |
| `test/e2e/device_family_replacement_crash_e2e_test.dart` | 2 | — |
| `test/e2e/device_link_write_retry_e2e_test.dart` | 2 | — |
| `test/e2e/device_process_worker_test.dart` | 1 | — |
| `test/e2e/device_snapshot_adoption_crash_e2e_test.dart` | 4 | — |
| `test/e2e/message_append_crash_e2e_test.dart` | 3 | — |
| `test/e2e/message_status_crash_e2e_test.dart` | 1 | — |
| `test/e2e/multi_device_e2e_test.dart` | 2 | — |
| `test/e2e/multi_device_extended_e2e_test.dart` | 2 | — |
| `test/e2e/multi_device_process_e2e_test.dart` | 1 | — |
| `test/e2e/multi_device_supplementary_e2e_test.dart` | 3 | — |
| `test/e2e/native_wall_clock_process_e2e_test.dart` | 14 | — |
| `test/e2e/onion_call_startup_process_e2e_test.dart` | 1 | — |
| `test/e2e/onion_device_link_process_e2e_test.dart` | 1 | — |
| `test/e2e/onion_family_delivery_process_e2e_test.dart` | 1 | — |
| `test/e2e/onion_sibling_call_latency_process_e2e_test.dart` | 1 | — |
| `test/e2e/onion_sibling_call_media_process_e2e_test.dart` | 1 | — |
| `test/e2e/onion_sibling_call_process_e2e_test.dart` | 1 | — |
| `test/e2e/revocation_author_crash_e2e_test.dart` | 1 | — |
| `test/e2e/revocation_write_retry_e2e_test.dart` | 1 | — |
| `test/embedded_yggdrasil_lock_test.dart` | 1 | Isolated lock |
| `test/embedded_yggdrasil_native_test.dart` | 2 | Isolated pair |
| `test/folder_publication_sdk_test.dart` | 3 | — |
| `test/folder_sync_root_gate_test.dart` | 1 | — |
| `test/mainline_checkpoint_test.dart` | 1 | Deferred node |
| `test/mainline_udp_restart_test.dart` | 1 | — |
| `test/mesh_directory_test.dart` | 1 | — |
| `test/native/add_identity_lifecycle_test.dart` | 7 | Storage |
| `test/native/archive_file_admission_test.dart` | 8 | Storage |
| `test/native/browser_pair_live_test.dart` | 1 | — |
| `test/native/compaction_entry_admission_test.dart` | 15 | Storage |
| `test/native/compaction_prepublication_test.dart` | 3 | — |
| `test/native/compaction_visible_outcome_test.dart` | 1 | — |
| `test/native/diagnose_ao_store_test.dart` | 1 | — |
| `test/native/download_resume_crash_test.dart` | 1 | Crash writers |
| `test/native/download_resume_native_test.dart` | 3 | Storage |
| `test/native/group_overlay_live_test.dart` | 1 | — |
| `test/native/group_segment_batch_read_test.dart` | 1 | — |
| `test/native/group_segment_presence_test.dart` | 1 | — |
| `test/native/headless_runtime_live_test.dart` | 1 | — |
| `test/native/hosted_node_metrics_test.dart` | 1 | — |
| `test/native/log_hash_integrity_live_test.dart` | 4 | — |
| `test/native/mailbox_deposit_xnode_live_test.dart` | 1 | — |
| `test/native/mailbox_discovery_live_test.dart` | 1 | — |
| `test/native/mailbox_fetch_live_test.dart` | 1 | — |
| `test/native/mailbox_fetch_testnet_live_test.dart` | 1 | — |
| `test/native/mailbox_orchestrator_live_test.dart` | 1 | — |
| `test/native/mailbox_put_remote_live_test.dart` | 1 | — |
| `test/native/mailbox_real_crypto_xnode_live_test.dart` | 1 | — |
| `test/native/mailbox_seal_open_live_test.dart` | 1 | — |
| `test/native/media_player_volume_test.dart` | 1 | — |
| `test/native/media_secondary_sender_live_test.dart` | 1 | — |
| `test/native/mixed_identity_session_live_test.dart` | 1 | — |
| `test/native/native_ratchet_storage_crash_test.dart` | 3 | Crash writers |
| `test/native/node_connect_agent_live_test.dart` | 1 | — |
| `test/native/node_connect_provision_live_test.dart` | 1 | — |
| `test/native/onion_roundtrip_live_test.dart` | 1 | — |
| `test/native/onion_stream_byte_live_test.dart` | 1 | — |
| `test/native/onion_stream_embedded_byte_live_test.dart` | 1 | — |
| `test/native/onion_stream_file_live_test.dart` | 1 | — |
| `test/native/onion_stream_swarm_live_test.dart` | 1 | — |
| `test/native/onion_testnet_live_test.dart` | 1 | — |
| `test/native/profile_avatar_native_pair_test.dart` | 4 | Avatar pairs |
| `test/native/profile_preferences_startup_test.dart` | 3 | — |
| `test/native/public_space_discovery_live_test.dart` | 1 | Three-node discovery |
| `test/native/relay_key_resolve_live_test.dart` | 1 | — |
| `test/native/relay_key_testnet_live_test.dart` | 1 | — |
| `test/native/relay_key_xnode_local_test.dart` | 1 | — |
| `test/native/rendezvous_xnode_local_test.dart` | 1 | — |
| `test/native/stand_cpu_profile_test.dart` | 1 | — |
| `test/native/storage_worker_timeline_live_test.dart` | 1 | — |
| `test/native/veil_app_messaging_live_test.dart` | 1 | — |
| `test/native/veil_connect_live_test.dart` | 1 | — |
| `test/native/veil_embedded_live_test.dart` | 1 | — |
| `test/native/veil_invite_live_test.dart` | 1 | — |
| `test/native/veil_media_screen_sources_live_test.dart` | 2 | — |
| `test/native/veil_orchestration_live_test.dart` | 1 | — |
| `test/native/veil_stack_live_test.dart` | 1 | — |
| `test/native/veil_transport_live_test.dart` | 1 | — |
| `test/native/veil_two_node_live_test.dart` | 1 | — |
| `test/native/windows_call_camera_native_test.dart` | 2 | — |
| `test/native/windows_toast_payload_native_test.dart` | 1 | — |
| `test/p2p_endpoint_service_test.dart` | 1 | — |
| `test/profile_preferences_owned_file_test.dart` | 2 | — |
| `test/public_nostr_native_test.dart` | 1 | — |
| `test/roster_storage_lifecycle_test.dart` | 1 | — |
| `test/stand_cpu_profile_test.dart` | 1 | — |
| `test/translate_ffi_test.dart` | 5 | — |
| `test/translation_engines_test.dart` | 2 | — |
| `test/veil_bundle_test.dart` | 1 | — |
| `test/yggdrasil_listener_native_test.dart` | 6 | — |
