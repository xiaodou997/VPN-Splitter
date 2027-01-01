# SPDX-License-Identifier: MIT
import ast, json, re, subprocess, sys, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PACKAGE = ROOT / 'Packages/ExternalFlow'
sys.path.insert(0, str(ROOT / 'tools/external'))  # The build scripts import each other by name.

class ExternalFlowContracts(unittest.TestCase):
    def provider_sources(self):
        directory = PACKAGE / 'Sources/ExternalFlowProvider'
        return ''.join(p.read_text() for p in sorted(directory.glob('*.swift')))

    def test_manifest_is_local_and_probe_only(self):
        package = json.loads(subprocess.check_output(
            ['swift', 'package', '--package-path', str(PACKAGE), 'dump-package'], text=True, timeout=30))
        deps = {Path(x['fileSystem'][0]['path']).resolve() for x in package['dependencies']}
        self.assertEqual(deps, {(ROOT / 'Packages/ExternalCore').resolve(), (ROOT / 'Packages/PolicyCore').resolve(),
                                (ROOT / 'Packages/ExternalFlowWire').resolve()})
        self.assertEqual({t['name'] for t in package['targets']},
                         {'ExternalFlowCore', 'ExternalFlowProvider', 'ExternalFlowCoreTests'})
        source = self.provider_sources()
        for token in ['NETransparentProxyProvider', 'includedNetworkRules', 'sourceAppSigningIdentifier',
                      'remoteHostname', 'return false', 'probe-report-v1']:
            self.assertIn(token, source)

    def test_flow02_flow03_relay_is_bounded_and_fail_closed(self):
        provider = self.provider_sources()
        core = (PACKAGE / 'Sources/ExternalFlowCore/ExternalFlowRelayCore.swift').read_text()
        udp_core = (PACKAGE / 'Sources/ExternalFlowCore/ExternalFlowUDPRelayCore.swift').read_text()
        wire = (ROOT / 'Packages/ExternalFlowWire/Sources/ExternalFlowWire/ExternalFlowRulesWire.swift').read_text()
        # The DIRECT data plane exists and binds the physical interface.
        for token in ['NWConnection(', '.open(withLocalFlowEndpoint:', 'requiredInterface',
                      'ExternalFlowRelay(', 'NWPathMonitor']:
            self.assertIn(token, provider)
        # FLOW-03: outbound UDP is intercepted next to TCP and relayed only as
        # an endpoint-keyed bounded NAT. UDP flows carry no remote endpoint at
        # handleNewFlow time, so the descriptor destination is always nil and
        # only APPLICATION/DOMAIN-class rules can take a UDP flow over; there
        # is no take-over-then-decide mechanism.
        for token in ['protocol: .UDP', 'NEAppProxyUDPFlow', 'readDatagrams', 'writeDatagrams',
                      'ExternalFlowUDPRelay(', 'remoteEndpointHost: nil']:
            self.assertIn(token, provider)
        # DNS never enters the proxy: destination port 53 (UDP and TCP) is
        # excluded at the interception layer, because a DNS flow's
        # remoteHostname would match DOMAIN rules and the port is invisible
        # before take-over (ADR-EX-FLOW-03 decision 6).
        self.assertIn('excludedNetworkRules', provider)
        self.assertIn('NWEndpoint.hostPort(host: "0.0.0.0", port: 53)', provider)
        for token in ['maxEndpointsPerFlow', 'maxDatagramBytes', '65_535', 'idleTimeout',
                      'ExternalFlowUDPEndpoint', 'ExternalFlowUDPDatagramSource',
                      'ExternalFlowUDPLinkFactory', 'idleExpired']:
            self.assertIn(token, udp_core)
        # UDP relays share the gate and the single concurrency registry.
        self.assertEqual(provider.count('registry.withSlot'), 2)
        self.assertNotIn('Task { await registry.release()', provider)
        # No payload persistence or logging anywhere in the data plane.
        for token in ['FileHandle', 'print(', 'NSLog', 'os_log', 'write(to:', 'payload']:
            self.assertNotIn(token, provider)
        for token in ['FileHandle', 'print(', 'NSLog', 'os_log', 'write(to:']:
            self.assertNotIn(token, udp_core)
        # Bounds: concurrency limit, chunk size, idle timeout.
        # ADR-EX-FLOW-17: room for that many open files, set before the provider starts.
        main = (ROOT / 'integrations/external-flow/main.swift').read_text()
        self.assertLess(main.index('setrlimit(RLIMIT_NOFILE'), main.index('startSystemExtensionMode()'))
        for token in ['maxConcurrent: 512', '65_536', 'idleTimeout: 75']:
            self.assertIn(token, core)
        for token in ['maxConcurrent', 'limitReached', 'cancel()']:
            self.assertIn(token, core)
        # Rules channel is structured, bounded and versioned.
        for token in ['external-flow-rules-v1', 'maxRules = 64', 'maxTargetBytes = 512', 'validated()']:
            self.assertIn(token, wire)

    def test_flow12_flows_end_with_the_app_and_open_after_the_upstream(self):
        engine = (PACKAGE / 'Sources/ExternalFlowProvider/ExternalFlowRelayEngine.swift').read_text()
        # An empty read without an error is the end of a UDP flow, not a wakeup.
        self.assertIn('guard let datagrams, !datagrams.isEmpty else { return nil }', engine)
        run = engine[engine.index('private func run('):engine.index('private func runUDP(')]
        self.assertLess(run.index('Self.established(connection)'), run.index('local.open()'))
        # A site that does not answer is a time-out for the program, not a Mac without a network.
        self.assertIn('local.fail(error.flowError)', run)
        for token in ['case .connectionRefused: .ECONNREFUSED', 'case .connectionTimedOut: .ETIMEDOUT', 'finish(.connectionTimedOut)']:
            self.assertIn(token, engine)
        self.assertIn('catch is ApplicationRouteQueue.Busy', run)
        self.assertIn('enableKeepalive = true', engine)
        # A TCP flow that was never opened must close with an error.
        self.assertNotIn('Self.close(flow)', run)
        # NEAppProxyErrorDomain always reaches the program as ENETDOWN.
        self.assertIn('NSError(domain: NSPOSIXErrorDomain', engine)
        self.assertNotIn('NSError(domain: NEAppProxyErrorDomain', engine)

    def test_int08_relay_pause_is_bounded_hot_and_fail_closed(self):
        provider = self.provider_sources()
        gate = (PACKAGE / 'Sources/ExternalFlowCore/ExternalFlowRelayGate.swift').read_text()
        controller = (ROOT / 'integrations/external-flow/FlowProbeController.swift').read_text()
        app = (ROOT / 'integrations/external-flow/FlowProbeApp.swift').read_text()
        # Fail-closed gate: a paused, DIRECT-matched flow is closed, never
        # relayed and never passed back to the system path.
        for token in ['enum ExternalFlowRelayGate', 'closedPaused',
                      'if paused { return .closedPaused }']:
            self.assertIn(token, gate)
        # The provider message write surface is exactly two parameterless verbs.
        for verb in ['relay-pause-v1', 'relay-resume-v1']:
            self.assertEqual(provider.count(f'Data("{verb}"'), 1)
        for token in ['engine.setPaused(true)', 'engine.setPaused(false)',
                      'recordRelayRefusedPaused', 'relayPaused']:
            self.assertIn(token, provider)
        # Pause is runtime-only: it never touches preferences or the rules channel.
        section = controller[controller.index('func setRelayPaused'):]
        section = section[:section.index('private static func')]
        self.assertNotIn('saveToPreferences', section)
        self.assertNotIn('VPNSplitterFlowRules', section)
        # Host-app control stays explicit buttons, nothing automatic.
        for token in ['setRelayPaused(true)', 'setRelayPaused(false)']:
            self.assertIn(token, app)
        self.assertNotIn('.task {', app)
        self.assertNotIn('.onAppear', app)

    def test_int09_isolation_guard_is_explicit_bounded_and_fail_closed(self):
        guard_src = (ROOT / 'integrations/external-flow/FlowProbeGuard.swift').read_text()
        controller = (ROOT / 'integrations/external-flow/FlowProbeController.swift').read_text()
        app = (ROOT / 'integrations/external-flow/FlowProbeApp.swift').read_text()
        logic = (PACKAGE / 'Sources/ExternalFlowCore/ExternalFlowGuardLogic.swift').read_text()
        project = (ROOT / 'tools/external/flow_project.py').read_text()
        # Pure decision core: bounded threshold, only two pause reasons, and
        # actuation rollback lives in the logic, not the UI.
        for token in ['failureThreshold = 2', 'case routeFormLost', 'case vpnPathDead',
                      'undoPause()', 'undoResume()', 'resumedFrom']:
            self.assertIn(token, logic)
        self.assertNotIn('import NetworkExtension', logic)
        self.assertNotIn('NWConnection', logic)
        # Guard host: read-only watchdog reuse plus dual-path bare-TCP probe,
        # actuation only through the two existing provider verbs.
        for token in ['ExternalWatchdogTracker', 'ExternalFlowGuardLogic',
                      'ExternalSystemSnapshotReader().capture()', 'NWPathMonitor',
                      'setRelayPausedAwaitable(true)', 'setRelayPausedAwaitable(false)',
                      'pollIntervalSeconds', 'probeTimeoutSeconds', 'beginActivity']:
            self.assertIn(token, guard_src)
        # Probe safety: a target covered by DIRECT rules is refused.
        for token in ['targetHitsDirectRule', 'targetMatchesDirectRule', 'ExternalFlowPolicy(rulesWire:']:
            self.assertIn(token, guard_src)
        # No persistence, no sleep prevention, no route/DNS/system mutation.
        for token in ['UserDefaults', 'idleSystemSleepDisabled', 'write(to:',
                      'Timer(', 'route ', 'resolv']:
            self.assertNotIn(token, guard_src)
        # Actuation goes through the controller's bounded awaitable path.
        self.assertIn('func setRelayPausedAwaitable', controller)
        self.assertIn('relayPauseRequest', controller)
        # UI is explicit buttons only; nothing starts automatically.
        for token in ['开启守卫', '关闭守卫', 'guard_.start()', 'guard_.stop()']:
            self.assertIn(token, app)
        # The app target compiles the guard and links the needed packages.
        self.assertIn('FlowProbeGuard.swift', project)
        for package_name in ['ExternalCore', 'PolicyCore', 'ExternalFlowCore']:
            self.assertIn(package_name, project)

    def test_builder_never_installs_or_executes(self):
        path = ROOT / 'tools/external/flow-build.py'
        project = ROOT / 'tools/external/flow_project.py'
        ast.parse(path.read_text()); ast.parse(project.read_text())
        source = path.read_text() + project.read_text()
        for token in ['systemextensionsctl', 'SMAppService', '/usr/bin/open', 'sudo', 'launchctl',
                      'OSSystemExtensionManager.shared.submitRequest']:
            self.assertNotIn(token, source)
        self.assertIn('/usr/bin/codesign', source)
        self.assertIn('LOCAL_DEVELOPER_ID_VERIFIED', source)
        self.assertIn('app-proxy-provider-systemextension', project.read_text())
        self.assertIn('wrapper.system-extension', (ROOT / 'tools/s1/generate-project.py').read_text())
        self.assertIn('com.apple.networkextension.app-proxy', project.read_text())
        self.assertIn('ExternalFlowProvider.ExternalTransparentProbeProvider', project.read_text())
        self.assertIn('CODE_SIGNING_ALLOWED=NO', path.read_text())
        if sys.platform != 'darwin':
            p = subprocess.run([sys.executable, str(path)], capture_output=True, text=True, timeout=10)
            self.assertEqual(p.returncode, 69)
            self.assertIn('execution=NOT_RUN', p.stderr)

    def test_signing_arguments_are_explicit_and_complete(self):
        import importlib.util
        path = ROOT / 'tools/external/flow-build.py'
        spec = importlib.util.spec_from_file_location('flow_build', path)
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        with self.assertRaises(SystemExit):
            module.parse_args(['--identity', 'Developer ID Application'])
        with self.assertRaises(SystemExit):
            module.parse_args(['--sign', '--identity', 'Developer ID Application',
                               '--team-id', 'ABCDE12345'])
        args = module.parse_args([
            '--sign', '--identity', 'Developer ID Application: Example (ABCDE12345)',
            '--team-id', 'ABCDE12345', '--app-profile', 'Flow Probe App',
            '--extension-profile', 'Flow Probe Extension'
        ])
        self.assertTrue(args.sign)
        self.assertEqual(args.team_id, 'ABCDE12345')
        with self.assertRaises(SystemExit):
            module.parse_args([
                '--sign', '--identity', 'Developer ID Application', '--team-id', 'bad',
                '--app-profile', 'A', '--extension-profile', 'B'
            ])

    def test_generated_systemextension_shape(self):
        import importlib.util, tempfile, plistlib
        spec = importlib.util.spec_from_file_location('flow_project', ROOT / 'tools/external/flow_project.py')
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory(prefix='flow-project-') as directory:
            project = module.generate(ROOT, Path(directory))
            self.assertTrue((project / 'project.pbxproj').is_file())
            folder = project.parent
            info = plistlib.loads((folder / 'extension-Info.plist').read_bytes())
            self.assertTrue(info['NSSystemExtensionUsageDescription'].strip())
            # OSSystemExtensionRequest .replace only swaps binaries when the
            # bundle version advances; a fixed version silently keeps the old
            # extension (observed 2026-10-14: FLOW-02 binary never installed).
            self.assertNotEqual(info['CFBundleVersion'], '1')
            self.assertRegex(info['CFBundleVersion'], r'^\d{8}\.\d{4}$')
            self.assertEqual(info['NetworkExtension']['NEProviderClasses']['com.apple.networkextension.app-proxy'],
                             'ExternalFlowProvider.ExternalTransparentProbeProvider')
            ent = plistlib.loads((folder / 'extension.entitlements').read_bytes())
            self.assertIn('app-proxy-provider-systemextension', ent['com.apple.developer.networking.networkextension'])
            text = (project / 'project.pbxproj').read_text()
            self.assertIn('VPN-Splitter-FlowProbe', text)
            self.assertIn('FlowProbeExtension', text)
            self.assertIn('wrapper.system-extension', text)

    def test_application_build_uses_product_window_and_isolates_legacy_probe(self):
        import importlib.util, tempfile, plistlib
        spec = importlib.util.spec_from_file_location('flow_project', ROOT / 'tools/external/flow_project.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        for applications, signed, marker in [(False, True, None), (True, False, 'Unsigned'), (True, True, 'Product1')]:
            with self.subTest(marker=marker), tempfile.TemporaryDirectory() as directory:
                project = module.generate(ROOT, Path(directory), applications=applications, signed=signed)
                graph = (project / 'project.pbxproj').read_text()
                for name in ['app', 'extension']:
                    info = plistlib.loads((project.parent / (name + '-Info.plist')).read_bytes())
                    self.assertEqual(info.get('VPNApplicationSplit'), marker)
                for token in ['SplitProductApp.swift', 'NativeApplicationProxy.swift',
                              'ApplicationReview.swift', 'ApplicationReviewPanel.swift',
                              'mascot-owl.webp', '/Licenses', 'VPN_APPLICATION_HOST']:
                    self.assertEqual(token in graph, applications)
                self.assertEqual('FlowProbeApp.swift' in graph, not applications)
                self.assertEqual('VPNRouteService' in graph, applications)
                if applications:
                    daemon = plistlib.loads((project.parent / (module.ROUTE_SERVICE + '.plist')).read_bytes())
                    self.assertEqual(daemon['MachServices'], {module.ROUTE_SERVICE: True})
                    self.assertFalse(daemon['RunAtLoad'])
                    self.assertFalse(daemon['KeepAlive'])
                    self.assertNotIn('Program', daemon)
                    self.assertEqual(daemon['BundleProgram'], 'Contents/Library/LaunchServices/VPNRouteService')

    def test_wireguard_is_an_explicit_second_provider_of_the_same_extension(self):
        import importlib.util, json, tempfile, plistlib
        spec = importlib.util.spec_from_file_location('flow_project', ROOT / 'tools/external/flow_project.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        rights_key = 'com.apple.developer.networking.networkextension'
        group_key = 'com.apple.security.application-groups'
        for wireguard, openvpn in [(False, False), (True, False), (True, True)]:
            with self.subTest(wireguard=wireguard, openvpn=openvpn), tempfile.TemporaryDirectory(prefix='with space ') as directory:
                run = Path(directory)
                generator = module.load_generator(ROOT)
                project = module.generate(ROOT, run, generator, applications=True, signed=True, wireguard=wireguard, openvpn=openvpn, team='ABCDE12345')
                folder = project.parent
                app, extension = [plistlib.loads((folder / (n + '-Info.plist')).read_bytes()) for n in ['app', 'extension']]
                self.assertRegex(module.PRODUCT_VERSION, r'^[0-9]+\.[0-9]+\.[0-9]+$')
                for info in (app, extension):
                    self.assertEqual(info['CFBundleShortVersionString'], module.PRODUCT_VERSION)
                self.assertEqual(app['CFBundleVersion'], extension['CFBundleVersion'])
                app_rights, extension_rights = [plistlib.loads((folder / (n + '.entitlements')).read_bytes()) for n in ['app', 'extension']]
                objects = json.loads((folder / 'project-objects.json').read_text())['objects']
                get = lambda label: objects[generator.ident(label)]
                sources = {Path(objects[objects[key]['fileRef']]['path']).name for key in get('tunnel.sources')['files']}
                products = [objects[key]['productName'] for key in get('tunnel.target')['packageProductDependencies']]
                settings = get('tunnel.DeveloperID')['buildSettings']
                classes = extension['NetworkExtension']['NEProviderClasses']
                self.assertEqual(len(products), len(set(products)))
                self.assertIn('com.apple.networkextension.app-proxy', classes)
                if not wireguard:
                    self.assertEqual(sources, {'main.swift'})
                    self.assertEqual(list(classes), ['com.apple.networkextension.app-proxy'])
                    self.assertNotIn('NEMachServiceName', extension['NetworkExtension'])
                    self.assertNotIn('OTHER_LDFLAGS', settings)
                    for info, rights in [(app, app_rights), (extension, extension_rights)]:
                        self.assertNotIn('VPNPacketFlowRuntime', info)
                        self.assertEqual(rights[rights_key], ['app-proxy-provider-systemextension'])
                        self.assertNotIn(group_key, rights)
                        self.assertNotIn('com.apple.security.network.server', rights)
                    continue
                group = 'ABCDE12345.' + module.APP_ID + '.managed'
                self.assertEqual(classes['com.apple.networkextension.packet-tunnel'], 'ExternalFlowProbe.PacketTunnelProvider')
                self.assertEqual(settings['PRODUCT_MODULE_NAME'], 'ExternalFlowProbe')
                self.assertEqual(extension['NetworkExtension']['NEMachServiceName'], group + '.credentials')
                self.assertTrue({'main.swift', 'PacketTunnelProvider.swift', 'ManagedPacketFlowSession.swift'} <= sources)
                self.assertTrue({'ExternalFlowProvider', 'ProviderConfiguration', 'WireGuardKit', 'ManagedSettingsApple'} <= set(products))
                self.assertIn(str(run.resolve() / 'lib/libwg-go.a'), settings['OTHER_LDFLAGS'])
                self.assertIn('VPNSPLITTER_PACKET_FLOW_RUNTIME', settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'])
                self.assertEqual({'OpenVPNEngine.swift', 'ManagedOpenVPNSession.swift'} <= sources, openvpn)
                self.assertEqual('VPNSPLITTER_OPENVPN_RUNTIME' in settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'], openvpn)
                self.assertEqual(str(run.resolve() / 'openvpn/libsplitter-openvpn.a') in settings['OTHER_LDFLAGS'], openvpn)
                for info in (app, extension): self.assertEqual(info.get('VPNOpenVPNRuntime'), True if openvpn else None)
                for info, rights in [(app, app_rights), (extension, extension_rights)]:
                    self.assertTrue(info['VPNPacketFlowRuntime'])
                    self.assertEqual(info['VPNManagedAppIdentifier'], module.APP_ID)
                    self.assertEqual(info['VPNManagedProviderIdentifier'], module.EXTENSION_ID)
                    self.assertEqual(info['VPNManagedMachService'], group + '.credentials')
                    self.assertEqual(rights[rights_key], ['app-proxy-provider-systemextension', 'packet-tunnel-provider-systemextension'])
                    self.assertEqual(rights[group_key], [group])
                # Binding the local UDP port needs this in the sandbox; the app is not sandboxed.
                self.assertIs(extension_rights['com.apple.security.network.server'], True)
                self.assertNotIn('com.apple.security.network.server', app_rights)
        with tempfile.TemporaryDirectory() as directory, self.assertRaises(ValueError):
            module.generate(ROOT, Path(directory), wireguard=True)
        with tempfile.TemporaryDirectory() as directory, self.assertRaises(ValueError):
            module.generate(ROOT, Path(directory), applications=True, openvpn=True)
        spec = importlib.util.spec_from_file_location('flow_build', ROOT / 'tools/external/flow-build.py')
        build = importlib.util.module_from_spec(spec); spec.loader.exec_module(build)
        self.assertTrue(build.parse_args(['--applications', '--wireguard', '--fetch']).wireguard)
        self.assertTrue(build.parse_args(['--applications', '--wireguard', '--openvpn']).openvpn)
        for wrong in [['--wireguard'], ['--applications', '--fetch'], ['--applications', '--openvpn']]:
            with self.assertRaises(SystemExit): build.parse_args(wrong)

    def test_an_updated_app_replaces_the_running_service_before_a_session(self):
        ui = ROOT / 'Packages/ExternalCore/Sources/ExternalPreview'
        session = (ui / 'RouteSession.swift').read_text()
        join = session.split('func join(_ part: Part)')[1].split('/// Throws what ended the session')[0]
        self.assertLess(join.index('environment.markerAbsent()'), join.index('environment.prepare()'))
        self.assertLess(join.index('environment.prepare()'), join.index('port.open()'))
        self.assertIn('prepare: { try await RouteServiceClient.registerAgainIfUpdated() }', session)
        client = (ROOT / 'Packages/ExternalControl/Sources/ExternalControl/RouteService.swift').read_text()
        update = client.split('func registerAgainIfUpdated()')[1].split('public static func checkConnection')[0]
        self.assertLess(update.index('unregisterEvenIfSilent()'), update.index('return try register()'))
        self.assertIn('kSecCodeInfoUnique', client)

    def test_an_uninstall_asks_the_system_and_leaves_other_apps_alone(self):
        # ADR-DIST-UNINST-01
        ui = ROOT / 'Packages/ExternalCore/Sources/ExternalPreview'
        proxy = (ROOT / 'integrations/external-flow/NativeApplicationProxy.swift').read_text()
        remove = proxy.split('func deactivate()')[1].split('private func submit')[0]
        self.assertLess(remove.index('requireInstall()'), remove.index('submit(removing: true)'))
        self.assertIn('OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: Self.providerID', proxy)
        session = (ui / 'RouteSession.swift').read_text().split('func removeService()')[1].split('private func send')[0]
        self.assertLess(session.index('self.isClean'), session.index('environment.remove()'))
        removal = (ui / 'SplitRemoval.swift').read_text()
        for forbidden in ['Process()', 'route flush', 'networksetup', 'systemextensionsctl', 'AppleScript', 'sudo']:
            self.assertNotIn(forbidden, removal + proxy)
        self.assertIn('hasPrefix(Self.prefix)', removal)
        # Nothing starts it but the button of its own sheet.
        for file in ui.glob('*.swift'):
            if file.name != 'SplitRemoval.swift': self.assertNotIn('removal.start(', file.read_text(), file.name)

    def test_the_service_undoes_its_rows_on_a_signal(self):
        # The signal arrives on a global queue. A closure that Swift binds to the main
        # actor stops the process there, before it has undone anything.
        service = (ROOT / 'Packages/ExternalExecution/Sources/RouteService/RouteServiceMain.swift').read_text()
        main = service.split('@main struct RouteServiceMain')[1]
        self.assertIn('signal: SIGTERM, queue: .global()', main)
        stop = main.split('let stop: @Sendable () -> Void = {')[1]
        self.assertLess(stop.index('await delegate.shutdown(); exit(0)'), stop.index('termination.setEventHandler(handler: stop)'))
        self.assertNotIn('setEventHandler {', main)

    def test_the_proxy_configuration_is_kept_and_asked_for_once(self):
        # ADR-EX-FLOW-18
        ui = ROOT / 'Packages/ExternalCore/Sources/ExternalPreview'
        proxy = (ROOT / 'integrations/external-flow/NativeApplicationProxy.swift').read_text()
        start = proxy.split('func start(_ id: UUID, beside tunnel: Bool)')[1].split('func exchange(')[0]
        end = proxy.split('func end(_ id: UUID)')[1].split('func remove()')[0]
        self.assertIn('kept ?? NETransparentProxyManager()', start)
        self.assertNotIn('removeFromPreferences', start + end)
        self.assertLess(end.index('stopVPNTunnel()'), end.index('saved.isEnabled = false'))
        self.assertEqual(proxy.count('removeFromPreferences()'), 1)
        self.assertNotIn('isOnDemandEnabled = true', proxy)
        split = (ui / 'ApplicationSplit.swift').read_text()
        removal = split.split('func removeConfiguration()')[1].split('func removeExtension()')[0]
        self.assertIn('port.remove()', removal)
        # What the log says about an ended session has no address or name in it.
        log = split.split('private func log(')[1].split('private func finish(')[0]
        for token in ['localizedDescription', 'target', 'selection', 'feedback', 'hosts']:
            self.assertNotIn(token, log)

    def test_applications_beside_a_tunnel_need_nothing_else(self):
        # ADR-MG-APP-01: no service, no route, no marker, and only the tunnel says which networks there are.
        part = (ROOT / 'Packages/ExternalCore/Sources/ExternalPreview/TunnelApplications.swift').read_text()
        for token in ['RouteSession', 'send(.', 'Marker', 'Logger(', 'print(', 'URLSession', 'defaults.set(', 'checkDirectPath']:
            self.assertNotIn(token, part)
        self.assertIn('port.start(id, beside: true)', part)
        paths = (ROOT / 'integrations/wireguard/ManagedTunnelPaths.swift').read_text()
        for token in ['Logger(', 'print(', 'UserDefaults', 'NWPathMonitor', 'write(to:']:
            self.assertNotIn(token, paths)
        self.assertEqual((ROOT / 'integrations/external-flow/main.swift').read_text().count('RelayTunnel.shared.paths ='), 1)
        for file in ['tools/external/flow_project.py', 'tools/provider/runtime_project.py']:
            self.assertIn('ManagedTunnelPaths.swift', (ROOT / file).read_text())

    def test_sites_and_applications_share_one_bounded_service_session(self):
        # ADR-EX-RULE-03
        ui = ROOT / 'Packages/ExternalCore/Sources/ExternalPreview'
        service = (ROOT / 'Packages/ExternalExecution/Sources/RouteService/RouteServiceMain.swift').read_text()
        lease = (ROOT / 'Packages/ExternalExecution/Sources/ExternalExecution/ExternalLease.swift').read_text()
        wire = (ROOT / 'Packages/ExternalControl/Sources/ExternalControl/RouteService.swift').read_text()
        kernel = (ROOT / 'Packages/ExternalExecution/Sources/CExternalRoute/external_route.c').read_text()
        # The root service never resolves a name; it only gets addresses and networks.
        for token in ['getaddrinfo', 'ExternalSystemResolver', 'String(contentsOf', 'Process()']:
            self.assertNotIn(token, service)
        self.assertEqual(re.findall(r'public let sites: (.*)', wire), ['[RouteBlock]?'])
        # Both kinds keep the same limit in every layer.
        # ADR-RULE-WILD-01: 64 written ones and 128 of names below a wildcard.
        self.assertIn('public static let hostLimit = 192', lease)
        self.assertIn('public static let siteLimit = 192', lease)
        self.assertIn('public static let maximumSites = 192', wire)
        self.assertRegex(kernel, r'ER_SCOPED_LIMIT 192\b')
        self.assertRegex(kernel, r'ER_SESSION_LIMIT 384\b')
        self.assertIn('static let hostLimit = 192', (ui / 'RouteSession.swift').read_text())
        self.assertIn('static let siteLimit = ExternalSites.maximumRoutes + Wildcard.maximumAddresses', (ui / 'RouteSession.swift').read_text())
        self.assertIn('public static let maximumAddresses = 128', (ROOT / 'Packages/PolicyCore/Sources/PolicyCore/Wildcards.swift').read_text())
        # The service enters the port of this app in the system's DNS settings, and nothing else.
        self.assertEqual(re.findall(r'SCDynamicStore(?:Set|Add|Remove|Notify)\w*', service), ['SCDynamicStoreAddTemporaryValue', 'SCDynamicStoreRemoveValue'])
        self.assertIn('kSCPropNetDNSServerAddresses as String: ["127.0.0.1"]', service)
        sites = (ROOT / 'Packages/ExternalCore/Sources/ExternalCore/ExternalSites.swift').read_text()
        self.assertIn('public static let maximumRoutes = 64', sites)
        # Only one place in the app opens a session, and names stay out of logs and storage.
        opened = [f.name for f in ui.glob('*.swift') if 'send(.open)' in f.read_text()]
        self.assertEqual(opened, ['RouteSession.swift'])
        split = (ui / 'SiteSplit.swift').read_text()
        for token in ['Logger(', 'print(', 'UserDefaults', 'write(to:', 'URLSession']:
            self.assertNotIn(token, split + sites)

    def test_component_rules_have_no_browser_specific_authorization(self):
        wire = (ROOT / 'Packages/ExternalFlowWire/Sources/ExternalFlowWire/ApplicationFlow.swift').read_text()
        ui = ROOT / 'Packages/ExternalCore/Sources/ExternalPreview'
        for source in [wire] + [(ui / file).read_text() for file in [
                'ApplicationSplit.swift', 'ExternalApplicationCatalog.swift', 'ApplicationReview.swift']]:
            for token in ['com.google.Chrome', 'Google Chrome Helper', 'Aperitif', 'chromeHelperCode']:
                self.assertNotIn(token, source)
        self.assertIn('VPNSplitterApplicationsV9', wire)
        self.assertIn('VPNSplitterApplicationsTunnelV2', wire)
        self.assertIn('s.lease?.sources?.match(', self.provider_sources())

    def test_product_policy_is_scoped_to_a_live_proxy_session(self):
        source = (ROOT / 'integrations/external-flow/NativeApplicationProxy.swift').read_text()
        for token in ['#if VPN_APPLICATION_HOST', 'managers.count == 1', 'provider.providerBundleIdentifier == Self.providerID',
                      'value.id == id', 'provider.providerConfiguration = [tunnel ? ApplicationFlowRequest.tunnelPreference : ApplicationFlowRequest.preference: id.uuidString]',
                      'saveToPreferences()', 'startVPNTunnel()', 'stopVPNTunnel()', 'removeFromPreferences()',
                      'session.sendProviderMessage(data)', 'token == active']:
            self.assertIn(token, source)
        for forbidden in ['ExternalFlowRulesBridgeStore', 'VPNSplitterFlowRules', 'SMAppService', 'URLSession', 'Process()']:
            self.assertNotIn(forbidden, source)
        provider = self.provider_sources()
        for token in ['ApplicationFlowLease(', 'cancelProxyWithError', 'metadata.sourceAppUniqueIdentifier',
                      'match(identifier: identifier, code: code)', 's.lease == nil || source?.owner != nil', 's.generation == ticket.generation',
                      'physical.index == Int(plan.interfaceIndex)', 'RelayAdmission.decide(']:
            self.assertIn(token, provider)
        self.assertIn('config[ApplicationFlowRequest.preference] == nil',
                      (ROOT / 'integrations/external-flow/FlowProbeController.swift').read_text())

    def test_flow_probe_control_is_explicit_and_not_automatic(self):
        controller = (ROOT / 'integrations/external-flow/FlowProbeController.swift').read_text()
        app = (ROOT / 'integrations/external-flow/FlowProbeApp.swift').read_text()
        project = (ROOT / 'tools/external/flow_project.py').read_text()
        for token in ['OSSystemExtensionRequest.activationRequest', 'NETransparentProxyManager.loadAllFromPreferences',
                      'saveToPreferences()', 'startVPNTunnel()', 'stopVPNTunnel()']:
            self.assertIn(token, controller)
        for token in ['activateExtension()', 'saveProbeConfiguration()', 'startProbe()', 'stopProbe()',
                      'reloadRules()']:
            self.assertIn(token, app)
        self.assertNotIn('.task { control.', app)
        self.assertNotIn('.onAppear', app)
        self.assertIn('FlowProbeController.swift', project)
        self.assertIn('app-proxy-provider-systemextension', project)

    def test_flow01d_report_bridge_is_counts_only_and_explicit(self):
        controller = (ROOT / 'integrations/external-flow/FlowProbeController.swift').read_text()
        app = (ROOT / 'integrations/external-flow/FlowProbeApp.swift').read_text()
        provider = self.provider_sources()
        wire = (ROOT / 'Packages/ExternalFlowWire/Sources/ExternalFlowWire/ExternalFlowProbeWire.swift').read_text()
        for token in ['sendProviderMessage', 'probe-report-v1', 'ExternalFlowProbeSnapshotStore.applicationStore',
                      'publishSnapshot()']:
            self.assertIn(token, controller + app + provider)
        for token in ['configurationCount', 'connectionStatus', 'providerReport',
                      'withSourceSigningIdentifier', 'withRemoteHostname',
                      'rulesLoaded', 'relayStarted', 'relayActive', 'relayCompleted',
                      'relayFailed', 'relayCancelled', 'relayRefusedInterface', 'relayRefusedLimit',
                      'relayPaused', 'relayRefusedPaused',
                      'relayUDPStarted', 'relayUDPActive', 'relayUDPCompleted',
                      'relayUDPFailed', 'relayUDPCancelled', 'relayUDPRefusedLimit']:
            self.assertIn(token, wire)
        for forbidden in ['hostname: String', 'signingIdentifier: String', 'ipAddress', 'remotePort', 'payload']:
            self.assertNotIn(forbidden, wire)
        self.assertIn('probe-report-v2', controller)
        self.assertIn('case Data("probe-report-v2".utf8)', provider)
        self.assertIn('report.format == ExternalFlowProbeReport.schema', controller)
        self.assertIn('external-flow-probe-v2', wire)
        self.assertIn('domainRuleSkippedHostnameNil', wire)
        self.assertIn('applicationMatches', wire)
        self.assertEqual(provider.count('evaluateWithDiagnostics(descriptor)'), 2)

    def test_flow02_rules_channel_is_explicit_and_user_local(self):
        controller = (ROOT / 'integrations/external-flow/FlowProbeController.swift').read_text()
        store = (ROOT / 'Packages/ExternalFlowWire/Sources/ExternalFlowWire/ExternalFlowRulesBridgeStore.swift').read_text()
        # Probe app copies rules into providerConfiguration only on explicit reload.
        for token in ['reloadRules', 'ExternalFlowRulesBridgeStore.applicationStore',
                      'VPNSplitterFlowRules', 'saveToPreferences()']:
            self.assertIn(token, controller)
        # Bridge file handling stays hardened: no following symlinks, 0600, bounded.
        for token in ['O_NOFOLLOW', '0o600', 'maximumBytes', 'renameat', 'rules.json']:
            self.assertIn(token, store)
        for forbidden in ['startVPNTunnel', 'NETransparentProxyManager', 'payload']:
            self.assertNotIn(forbidden, store)

    def test_the_app_carries_the_licenses_of_what_it_contains(self):
        # ADR-DIST-LIC-01
        import licenses, tempfile
        core = json.loads((ROOT / 'third-party/openvpn/build-lock.json').read_text())['sources']['openvpn3']
        wireguard = ['VPN Splitter', 'DB-IP IP to Country Lite', 'WireGuardKit', 'wireguard-go', 'Go']
        names = {(False, False): wireguard[:2], (True, False): wireguard,
                 (True, True): wireguard + ['OpenVPN 3 Core', 'Unicode 转换代码', 'Asio', 'OpenSSL']}
        for (first, second), expected in names.items():
            with self.subTest(expected=expected), tempfile.TemporaryDirectory() as directory:
                app = Path(directory) / 'VPN Splitter.app'
                resources = app / 'Contents/Resources'; resources.mkdir(parents=True)
                with self.assertRaises(ValueError): licenses.check(app)
                index = licenses.write(ROOT, resources, wireguard=first, openvpn=second) / licenses.INDEX
                data = index.read_bytes(); items = json.loads(data)
                self.assertEqual([item['name'] for item in items], expected + ["V2Fly domain-list-community"])
                # The app decodes exactly these fields.
                self.assertTrue(all(set(item) == {'name', 'version', 'license', 'copyright', 'source', 'note', 'text'} for item in items))
                licenses.check(app, data)
                with self.assertRaises(ValueError): licenses.check(app, data + b' ')
                index.write_text('[]')
                with self.assertRaises(ValueError): licenses.check(app)
                self.assertIn('https://creativecommons.org/licenses/by/4.0/', items[1]['text'])
                if second:
                    notice = items[5]
                    self.assertIn('Mozilla Public License', notice['text'])
                    self.assertIn(core['revision'], notice['note']); self.assertEqual(notice['source'], core['url'])
        for name in ['flow-build.py', 'product-dmg.py']:
            self.assertIn('licenses.check(app', (ROOT / 'tools/external' / name).read_text())
            self.assertIn('regions.check(app', (ROOT / 'tools/external' / name).read_text())
        # The three pinned Go modules share one text; it is the one that is shown.
        self.assertIn('Copyright 2009 The Go Authors', (ROOT / 'third-party/wireguard-go/go.LICENSE.reference').read_text())

    def test_the_table_of_the_regions_is_the_one_that_was_registered(self):
        # ADR-RULE-GEO-01. The same rows always give the same bytes, and nobody is left out or counted twice.
        import regions, struct, tempfile
        def text(*rows): return ''.join(','.join(row) + '\n' for row in rows)
        ipv6 = ('::,2001:1ff:ffff:ffff:ffff:ffff:ffff:ffff,ZZ', '2001:200::,ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,JP')
        good = text(('0.0.0.0', '0.255.255.255', 'ZZ'), ('1.0.0.0', '1.0.0.255', 'CN'), ('1.0.1.0', '1.255.255.255', 'CN'),
                    ('2.0.0.0', '255.255.255.255', 'JP'), *(row.split(',') for row in ipv6))
        data = regions.table(good, '2026-12')
        self.assertEqual(data, regions.table(good, '2026-12'))
        self.assertEqual(regions.HEADER.unpack_from(data), (regions.MAGIC, 202612, 3, 3, 2)) # The two rows of CN are one.
        self.assertEqual(data[24:30], b'CNJPZZ')
        self.assertEqual(struct.unpack_from('<3I', data, 24 + 6 + 16), (0, 1 << 24, 2 << 24)); self.assertEqual(data[-3:], bytes([2, 0, 1]))
        for bad in [good.replace('1.0.1.0,', '1.0.2.0,'), good.replace('1.0.1.0,', '1.0.0.9,'), good.replace(',CN', ',cn'),
                    good.replace('255.255.255.255,JP', '255.255.255.254,JP'), good + good, '']:
            with self.assertRaises(ValueError): regions.table(bad, '2026-12')

        lock = regions.lock(); table = regions.checked().read_bytes()
        self.assertEqual((lock['license'], lock['attribution'], lock['table']['bytes']), ('CC-BY-4.0', 'IP Geolocation by DB-IP', len(table)))
        self.assertEqual(regions.HEADER.unpack_from(table)[1], int(lock['month'].replace('-', '')))
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory); (folder / regions.LOCK).write_text(json.dumps(lock)); (folder / regions.TABLE).write_bytes(table[:-1] + b'\0')
            with self.assertRaises(ValueError): regions.checked(folder)
            app = folder / 'VPN Splitter.app'; resources = app / 'Contents/Library/SystemExtensions/one.systemextension/Contents/Resources'
            resources.mkdir(parents=True)
            with self.assertRaises(ValueError): regions.check(app)
            (resources / regions.TABLE).write_bytes(table); regions.check(app)
        # Nobody is asked about an address: the app never opens the page or the download.
        for source in [*(ROOT / 'Packages/ExternalCore/Sources').rglob('*.swift'), *(ROOT / 'Packages/ExternalFlowWire/Sources').rglob('*.swift')]:
            self.assertNotIn('download.db-ip.com', source.read_text())

    def test_provider_source_parses_for_mac(self):
        directory = PACKAGE / 'Sources/ExternalFlowProvider'
        for source in sorted(directory.glob('*.swift')):
            p = subprocess.run(['swiftc', '-frontend', '-parse', '-target', 'arm64-apple-macos26.0', str(source)],
                               capture_output=True, text=True, timeout=30)
            self.assertEqual(p.returncode, 0, str(source) + p.stdout + p.stderr)

if __name__ == '__main__':
    unittest.main()
