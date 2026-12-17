import 'package:beecount/services/automation/bank_email_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BankEmailParser', () {
    test('parses ZA Bank successful HKD card charge', () {
      final event = BankEmailParser.parse(
        messageId: 'za-1',
        sender: 'notification@service.bank.za.group',
        subject: '💳 你的 ZA Card 有一笔交易',
        body: '''
        <div>
          <p>你好 RUNZE,</p>
          <p>你于 2026-11-22 21:07:07 使用 ZA Card (0311) 完成一笔以下消费</p>
          <p>消费金额：</p>
          <h2>HKD 8.00</h2>
          <p>消费商户：Google One</p>
        </div>
        ''',
        receivedAt: DateTime(2026, 11, 22, 21, 7, 10),
      );

      expect(event.kind, BankEmailEventKind.charge);
      expect(event.bankName, '众安银行');
      expect(event.cardLast4, '0311');
      expect(event.currency, 'HKD');
      expect(event.amount, 8.00);
      expect(event.merchant, 'Google One');
      expect(event.happenedAt, DateTime(2026, 11, 22, 21, 7, 7));
    });

    test('skips ZA Bank failed transaction email', () {
      final event = BankEmailParser.parse(
        messageId: 'za-fail-1',
        sender: 'notification@service.bank.za.group',
        subject: '😮 交易失败',
        body:
            '交易失败\n你好 RUNZE,\n你于 Wise 的 ZA Card (0311) 消费 HKD 226.01 因为港元储蓄账户余额不足而被拒绝。',
        receivedAt: DateTime(2026, 5, 17, 14, 38),
      );

      expect(event.kind, BankEmailEventKind.failed);
      expect(event.bankName, '众安银行');
      expect(event.cardLast4, '0311');
    });

    test('parses CMB Alipay quick payment without picking up balance', () {
      final event = BankEmailParser.parse(
        messageId: 'cmb-1',
        sender: '95555@message.cmbchina.com',
        subject: '一卡通账户变动通知',
        body: '您账户0906于12月17日17:20在支付宝-徐嘉振快捷支付0.12元，余额14619.92',
        receivedAt: DateTime(2026, 12, 17, 17, 20),
      );

      expect(event.kind, BankEmailEventKind.charge);
      expect(event.bankName, '招商银行');
      expect(event.cardLast4, '0906');
      expect(event.paymentChannel, '支付宝');
      expect(event.merchant, '徐嘉振');
      expect(event.currency, 'CNY');
      expect(event.amount, 0.12);
      expect(event.happenedAt, DateTime(2026, 12, 17, 17, 20));
    });

    test('parses CMB pre-authorization hold email', () {
      final event = BankEmailParser.parse(
        messageId: 'cmb-hold-1',
        sender: '95555@message.cmbchina.com',
        subject: '一卡通账户变动通知',
        body:
            '您账户0906于12月17日17:40在Microsoft*Store msbill.info WA预授权冻结CNY7.00（人民币7.00），请留意后续扣款通知。',
        receivedAt: DateTime(2026, 12, 17, 17, 40),
      );

      expect(event.kind, BankEmailEventKind.preAuthHold);
      expect(event.bankName, '招商银行');
      expect(event.cardLast4, '0906');
      expect(event.currency, 'CNY');
      expect(event.amount, 7.00);
      expect(event.merchant, 'Microsoft*Store msbill.info WA');
    });

    test('parses CMB pre-authorization cancel email', () {
      final event = BankEmailParser.parse(
        messageId: 'cmb-cancel-1',
        sender: '95555@message.cmbchina.com',
        subject: '一卡通账户变动通知',
        body: '您账户0906于12月17日17:40撤销境外消费授权人民币7.00',
        receivedAt: DateTime(2026, 12, 17, 17, 40),
      );

      expect(event.kind, BankEmailEventKind.preAuthCancel);
      expect(event.bankName, '招商银行');
      expect(event.cardLast4, '0906');
      expect(event.currency, 'CNY');
      expect(event.amount, 7.00);
    });

    test('matches allowed senders by exact email or domain', () {
      expect(
        BankEmailParser.matchesAllowedSender(
          '95555@message.cmbchina.com',
          BankEmailParser.defaultSenders,
        ),
        isTrue,
      );
      expect(
        BankEmailParser.matchesAllowedSender(
          'notification@service.bank.za.group',
          BankEmailParser.defaultSenders,
        ),
        isTrue,
      );
      expect(
        BankEmailParser.matchesAllowedSender(
          'promo@random-store.com',
          BankEmailParser.defaultSenders,
        ),
        isFalse,
      );
    });
  });
}
