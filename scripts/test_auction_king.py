import contextlib
import io
import unittest

from scripts import desktop_worker, zombie_click
from scripts.zombie_tasks.resume import DAILY_TASK_IDS


class AuctionKingTests(unittest.TestCase):
    def test_catalog_order_and_position_choices(self):
        self.assertEqual(DAILY_TASK_IDS[4], 'auction.king')
        catalog = desktop_worker.build_catalog()
        command = next(c for c in catalog['commands'] if c['id'] == 'auction-king')
        field = next(a for a in command['args'] if a['name'] == 'auction_entry_position')
        self.assertEqual(field['choices'], list(range(1, 9)))
        self.assertEqual(field['shared_key'], 'auction.entry_position')

    def test_dry_run_has_ordered_task_and_shop_actions(self):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            result = zombie_click.main(['--mock-bounds', '2,33,508,949', 'auction-king', '--dry-run'])
        self.assertEqual(result, 0)
        text = output.getvalue()
        for action in ('auction_entry', 'auction_tasks', 'auction_claim', 'auction_tasks_close', 'auction_shop', 'auction_purchase', 'play_shop_max', 'play_shop_buy', 'play_shop_reward_dismiss', 'play_shop_modal_close', 'auction_shop_close', 'back_bottom_left'):
            self.assertIn(action, text)

    def test_sequence_scrolls_before_entering_for_position_eight(self):
        from unittest.mock import patch
        from scripts.zombie_tasks import auction
        from scripts.zombie_common import Bounds
        args = zombie_click.build_parser().parse_args(['auction-king'])
        args.mock_bounds = Bounds('test', 'test', 2, 33, 508, 949)
        with patch.object(auction, 'prepare_command_bounds', return_value=args.mock_bounds), patch.object(auction, 'perform_action') as click, patch.object(auction, 'prepare_home_entry') as scroll, patch.object(auction, '_purchase_play_shop_item') as purchase:
            self.assertEqual(auction.command_auction_king(args), 0)
            self.assertEqual([call.args[0] for call in click.call_args_list], ['auction_entry', 'auction_tasks', 'auction_claim', 'reward_dismiss', 'auction_tasks_close', 'auction_shop', 'auction_shop_close', 'back_bottom_left'])
            self.assertEqual(purchase.call_args.args[2], 'auction_purchase')
            click.reset_mock()
            args.auction_entry_position = 8
            self.assertEqual(auction.command_auction_king(args), 0)
            scroll.assert_called_with(8, args.mock_bounds)
            self.assertEqual(click.call_args_list[0].args[1:3], (79, 458))
