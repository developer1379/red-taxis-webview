import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/session/session_controller.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../application/booking_draft_controller.dart';

/// One selectable payment option.
class PaymentOption {
  const PaymentOption({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.icon,
  });

  final String id;
  final String label;
  final String subtitle;
  final IconData icon;
}

const List<PaymentOption> kPublicPaymentOptions = [
  PaymentOption(
    id: 'cash',
    label: 'Cash',
    subtitle: 'Pay the driver directly',
    icon: Icons.payments_outlined,
  ),
  PaymentOption(
    id: 'card',
    label: 'Card',
    subtitle: 'Pay by card',
    icon: Icons.credit_card,
  ),
  PaymentOption(
    id: 'applePay',
    label: 'Apple Pay',
    subtitle: 'Pay with Apple Pay',
    icon: Icons.phone_iphone,
  ),
];

const PaymentOption kAccountPaymentOption = PaymentOption(
  id: 'account',
  label: 'Bill to account',
  subtitle: 'Charge your business account',
  icon: Icons.business_center_outlined,
);

PaymentOption paymentOptionById(String id) => [
  ...kPublicPaymentOptions,
  kAccountPaymentOption,
].firstWhere((o) => o.id == id, orElse: () => kPublicPaymentOptions.first);

/// Compact "Cash  ›" row shown on the review screen; tapping opens a bottom
/// sheet to change method without leaving the page.
class PaymentMethodTile extends ConsumerWidget {
  const PaymentMethodTile({super.key, this.enabled = true});

  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final method = ref.watch(
      bookingDraftProvider.select((d) => d.paymentMethod),
    );
    final option = paymentOptionById(method);
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: enabled ? () => _pick(context, ref) : null,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Row(
          children: [
            Icon(option.icon, size: 22, color: theme.colorScheme.onSurface),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Text(
                option.label,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Text(
              'Change',
              style: theme.textTheme.labelMedium?.copyWith(
                color: AppColors.neutral500,
              ),
            ),
            const Icon(Icons.chevron_right, size: 20),
          ],
        ),
      ),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final isAccount = ref.read(currentUserProvider)?.isAccount ?? false;
    final options = [
      ...kPublicPaymentOptions,
      if (isAccount) kAccountPaymentOption,
    ];
    final selected = ref.read(bookingDraftProvider).paymentMethod;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final o in options)
              ListTile(
                leading: Icon(o.icon),
                title: Text(o.label),
                subtitle: Text(o.subtitle),
                trailing: o.id == selected
                    ? const Icon(Icons.check_circle, color: AppColors.success)
                    : null,
                onTap: () => Navigator.of(ctx).pop(o.id),
              ),
            const SizedBox(height: AppSpacing.sm),
          ],
        ),
      ),
    );
    if (picked != null) {
      ref.read(bookingDraftProvider.notifier).setPaymentMethod(picked);
    }
  }
}
