"""Sealed board and chip minimums never exceed each Mac's first Apple release."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
POLICY_SOURCE = ROOT / 'Sources/AuroraAppleInstaller/NativeInspectionPolicySource.swift'
LAUNCH_BUILDS = ROOT / 'scripts/board-launch-builds.json'
QUALIFICATION = ROOT / 'scripts/firmware-qualification.json'
SUPPORTED = ROOT / 'scripts/supported-models.json'

BUILD = re.compile(r'^[0-9]{2}[A-Z][0-9]{1,5}[a-z]?$')
CHIP = re.compile(r'^0x[0-9a-f]{4}$')
VERSION = re.compile(r'^[0-9]+(\.[0-9]+){1,2}$')


def version_key(value):
    return tuple(int(part) for part in value.split('.'))


def sealed_policy():
    text = POLICY_SOURCE.read_text()
    start = text.index('#"""') + len('#"""')
    end = text.index('"""#', start)
    return json.loads(text[start:end])


class BoardLaunchMinimumTests(unittest.TestCase):
    def setUp(self):
        self.policy = sealed_policy()
        self.record = json.loads(LAUNCH_BUILDS.read_text())
        self.boards = self.record['boards']

    def test_launch_record_covers_every_supported_board(self):
        self.assertEqual(self.record['schema_version'], 1)
        manifest = json.loads(SUPPORTED.read_text())
        supported = {identifier.removeprefix('apple,') for identifier in manifest['supported']}
        self.assertEqual(set(self.boards), set(self.policy['devices']))
        self.assertEqual(set(self.boards), supported)
        for board, info in self.boards.items():
            self.assertEqual(info['board_config'].lower(), board + 'ap', board)
            self.assertRegex(info['chip_id'], CHIP, board)
            self.assertRegex(info['first_restore_version'], VERSION, board)
            self.assertRegex(info['first_restore_build'], BUILD, board)
            self.assertRegex(info['sucatalog_min_version'], VERSION, board)
            self.assertRegex(info['sucatalog_min_build'], BUILD, board)

    def test_no_board_minimum_exceeds_its_first_supported_apple_build(self):
        for board, info in self.boards.items():
            device = self.policy['devices'][board]
            chip_decimal = str(int(info['chip_id'], 16))
            self.assertIn(chip_decimal, self.policy['chipMinimum'], board)
            chip_min = self.policy['chipMinimum'][chip_decimal]
            launch = info['first_restore_version']
            self.assertLessEqual(
                version_key(device['minimum']), version_key(launch),
                f'{board}: device minimum {device["minimum"]} exceeds launch {launch}')
            self.assertLessEqual(
                version_key(chip_min), version_key(launch),
                f'{board}: chipMinimum[{chip_decimal}] {chip_min} exceeds launch {launch}')
            effective = max((chip_min, device['minimum']), key=version_key)
            self.assertLessEqual(
                version_key(effective), version_key(launch),
                f'{board}: effective hardware minimum {effective} exceeds launch {launch}')
            if 'defaultMinimum' in device:
                self.assertGreater(
                    version_key(device['defaultMinimum']), version_key(effective),
                    f'{board}: defaultMinimum {device["defaultMinimum"]} not above {effective}')

    def test_chip_minimums_never_exceed_earliest_board_on_each_chip(self):
        earliest_by_chip = {}
        for info in self.boards.values():
            chip_decimal = str(int(info['chip_id'], 16))
            launch = info['first_restore_version']
            prev = earliest_by_chip.get(chip_decimal)
            if prev is None or version_key(launch) < version_key(prev):
                earliest_by_chip[chip_decimal] = launch
        self.assertEqual(set(earliest_by_chip), set(self.policy['chipMinimum']))
        for chip_decimal, earliest in earliest_by_chip.items():
            chip_min = self.policy['chipMinimum'][chip_decimal]
            self.assertLessEqual(
                version_key(chip_min), version_key(earliest),
                f'chip {chip_decimal}: minimum {chip_min} exceeds earliest board {earliest}')

    def test_chip_ids_agree_with_firmware_qualification_records(self):
        qualification = json.loads(QUALIFICATION.read_text())
        for pin in qualification['pins'].values():
            for board, proof in pin.get('experimental_boards', {}).items():
                self.assertEqual(
                    self.boards[board]['chip_id'], proof['manifest_identity']['chip_id'], board)

    def test_j616s_allows_26_6_2_override_while_keeping_27_2_default(self):
        j616s = self.policy['devices']['j616s']
        self.assertEqual(j616s['minimum'], '15.1')
        self.assertEqual(j616s['defaultMinimum'], '27.2')
        self.assertEqual(self.policy['chipMinimum'][str(0x6040)], '15.1')


if __name__ == '__main__':
    unittest.main()
