import 'package:flutter/material.dart';

import '../../../../core/theme/tokens.dart';
import '../../domain/enquiry_location.dart';
import 'enquiry_form_section.dart';
import 'form/enquiry_location_field.dart';

/// Customer name, phone, email, and location fields for the enquiry form.
class EnquiryFormCustomerFields extends StatelessWidget {
  const EnquiryFormCustomerFields({
    super.key,
    required this.nameController,
    required this.phoneController,
    required this.emailController,
    required this.whatsappController,
    required this.locationController,
    required this.locationPlace,
    required this.onLocationPlaceChanged,
    this.requireKnownLocation = false,
    this.phoneFooter,
    this.showLocation = true,
  });

  final TextEditingController nameController;
  final TextEditingController phoneController;
  final TextEditingController emailController;
  final TextEditingController whatsappController;
  final TextEditingController locationController;

  /// Google Maps place attached to the location text (null for free text).
  final EnquiryPlace? locationPlace;
  final ValueChanged<EnquiryPlace?> onLocationPlaceChanged;

  /// The enquiry will be saved as approved: a city-only location is rejected.
  final bool requireKnownLocation;

  /// Shown under the phone / email row (e.g. existing-customer and duplicate cards).
  final Widget? phoneFooter;

  /// False for a multi-function booking: each function has its own location.
  final bool showLocation;

  @override
  Widget build(BuildContext context) {
    return EnquiryFormSection(
      eyebrow: 'The customer',
      title: 'Customer Information',
      children: [
        TextFormField(
          controller: nameController,
          scrollPadding: kEnquiryFieldScrollPadding,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: 'Customer Name *',
            prefixIcon: Icon(Icons.person_outline_rounded),
          ),
          validator: (value) {
            if (value == null || value.trim().isEmpty) {
              return 'Please enter customer name';
            }
            return null;
          },
        ),
        const SizedBox(height: kEnquiryFieldGap),
        EnquiryFieldPair(
          first: TextFormField(
            controller: phoneController,
            scrollPadding: kEnquiryFieldScrollPadding,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Phone Number *',
              prefixIcon: Icon(Icons.phone_outlined),
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Please enter phone number';
              }
              final digits = value.replaceAll(RegExp(r'[^0-9]'), '');
              if (digits.length < 7) {
                return 'Enter a valid phone number (at least 7 digits)';
              }
              if (digits.length > 15) {
                return 'Phone number is too long';
              }
              return null;
            },
          ),
          second: TextFormField(
            controller: emailController,
            scrollPadding: kEnquiryFieldScrollPadding,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'Email (optional)',
              prefixIcon: Icon(Icons.email_outlined),
            ),
            validator: (value) {
              final trimmed = value?.trim() ?? '';
              if (trimmed.isEmpty) return null;
              if (!trimmed.contains('@')) return 'Enter a valid email';
              return null;
            },
          ),
        ),
        const SizedBox(height: kEnquiryFieldGap),
        TextFormField(
          controller: whatsappController,
          scrollPadding: kEnquiryFieldScrollPadding,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(
            labelText: 'WhatsApp number (only if different)',
            prefixIcon: Icon(Icons.chat_outlined),
          ),
          validator: (value) {
            final digits = (value ?? '').replaceAll(RegExp(r'[^0-9]'), '');
            if ((value ?? '').trim().isEmpty) return null;
            if (digits.length < 7 || digits.length > 15) return 'Enter a valid WhatsApp number';
            return null;
          },
        ),
        if (phoneFooter != null) ...[const SizedBox(height: AppTokens.space3), phoneFooter!],
        if (showLocation) ...[
          const SizedBox(height: kEnquiryFieldGap),
          EnquiryLocationField(
            controller: locationController,
            place: locationPlace,
            onPlaceChanged: onLocationPlaceChanged,
            requireKnownLocation: requireKnownLocation,
          ),
        ],
      ],
    );
  }
}
