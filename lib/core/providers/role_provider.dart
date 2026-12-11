import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/models/user_model.dart';
import '../services/firebase_auth_service.dart';
import '../services/firestore_service.dart';

/// Riverpod provider that streams the current user's role information.
///
/// This provider determines the user's role based on their authentication
/// state and user data. It provides a [Stream<UserRole>] that emits the
/// user's role whenever it changes.
///
/// The role is read live from `users/{uid}.role` (case-insensitive).
///
/// Returns a [StreamProvider<UserRole>] that emits:
/// - [UserRole.admin] for administrators
/// - [UserRole.staff] for staff members or unauthenticated users
/// - nothing (stays loading) while auth state is resolving
/// - an error if auth state errors
///
/// Usage:
/// ```dart
/// final roleAsync = ref.watch(roleProvider);
/// roleAsync.when(
///   data: (role) {
///     if (role == UserRole.admin) {
///       // Show admin features
///     } else {
///       // Show staff features
///     }
///   },
///   loading: () => CircularProgressIndicator(),
///   error: (error, stack) => Text('Error: $error'),
/// );
/// ```
final roleProvider = StreamProvider<UserRole>((ref) {
  final currentUser = ref.watch(currentUserProvider);
  final firestoreService = ref.watch(firestoreServiceProvider);

  return currentUser.when(
    data: (user) {
      if (user == null) {
        return Stream.value(UserRole.staff);
      }

      return firestoreService.watchUser(user.uid).map((snap) {
        final data = snap.data();
        final roleString = data?['role']?.toString().trim().toLowerCase() ?? 'staff';
        return roleString == 'admin' ? UserRole.admin : UserRole.staff;
      });
    },
    // While auth is resolving, emit nothing so consumers stay in loading
    // instead of briefly seeing "staff" (admin flicker / "Access denied").
    // A never-completing stream keeps the StreamProvider in AsyncLoading; it
    // is cancelled when auth resolves and this provider rebuilds.
    loading: () => Stream<UserRole>.fromFuture(Completer<UserRole>().future),
    error: (error, stack) => Stream<UserRole>.error(error, stack),
  );
});

/// Riverpod provider that checks if the current user has admin privileges.
///
/// This provider returns a boolean indicating whether the current user
/// has administrator role. It watches the [roleProvider] and returns
/// `true` if the user's role is [UserRole.admin], `false` otherwise.
///
/// Returns a [Provider<bool>] that provides:
/// - `true` if the user is an administrator
/// - `false` if the user is staff or unauthenticated
///
/// Usage:
/// ```dart
/// final isAdmin = ref.watch(isAdminProvider);
/// if (isAdmin) {
///   // Show admin-only UI elements
///   return AdminPanel();
/// } else {
///   // Show staff UI elements
///   return StaffPanel();
/// }
/// ```
final isAdminProvider = Provider<bool>((ref) {
  final role = ref.watch(roleProvider);
  return role.when(
    data: (userRole) => userRole == UserRole.admin,
    loading: () => false,
    error: (error, stack) => false,
  );
});

/// Riverpod provider that checks if the current user has staff privileges.
///
/// This provider returns a boolean indicating whether the current user
/// has staff role. It watches the [roleProvider] and returns `true`
/// if the user's role is [UserRole.staff], `false` otherwise.
///
/// Returns a [Provider<bool>] that provides:
/// - `true` if the user is staff
/// - `false` if the user is admin or unauthenticated
///
/// Usage:
/// ```dart
/// final isStaff = ref.watch(isStaffProvider);
/// if (isStaff) {
///   // Show staff-specific features
///   return StaffDashboard();
/// }
/// ```
final isStaffProvider = Provider<bool>((ref) {
  final role = ref.watch(roleProvider);
  return role.when(
    data: (userRole) => userRole == UserRole.staff,
    loading: () => false,
    error: (error, stack) => false,
  );
});

/// Alias for isAdminProvider to maintain compatibility with existing code.
///
/// This provider is equivalent to [isAdminProvider] and is used in
/// components that expect this specific name.
final currentUserIsAdminProvider = isAdminProvider;

/// Provider that provides the current user with Firestore data.
///
/// This provider combines authentication state with Firestore user data
/// to provide a complete user profile. It watches the authentication
/// state and fetches corresponding user data from Firestore.
///
/// Returns a [StreamProvider<UserModel?>] that provides:
/// - [UserModel] with complete user data if authenticated
/// - `null` if not authenticated
///
/// Usage:
/// ```dart
/// final userAsync = ref.watch(currentUserWithFirestoreProvider);
/// userAsync.when(
///   data: (user) {
///     if (user != null) {
///       return Text('Welcome, ${user.name}');
///     } else {
///       return Text('Please sign in');
///     }
///   },
///   loading: () => CircularProgressIndicator(),
///   error: (error, stack) => Text('Error: $error'),
/// );
/// ```
final currentUserWithFirestoreProvider = StreamProvider<UserModel?>((ref) {
  final authUserAsync = ref.watch(currentUserProvider);
  final firestoreService = ref.watch(firestoreServiceProvider);

  return authUserAsync.when(
    data: (authUser) {
      if (authUser == null) {
        return Stream.value(null);
      }

      return firestoreService.watchUser(authUser.uid).map((snap) {
        final data = snap.data();
        if (data == null) {
          return UserModel(
            uid: authUser.uid,
            name: authUser.displayName ?? 'User',
            email: authUser.email ?? '',
            phone: authUser.phoneNumber ?? '',
            role: UserRole.staff,
          );
        }

        final roleString = (data['role'] as String?) ?? 'staff';
        return UserModel(
          uid: authUser.uid,
          name: (data['name'] as String?) ?? (authUser.displayName ?? 'User'),
          email: (data['email'] as String?) ?? (authUser.email ?? ''),
          phone: (data['phone'] as String?) ?? (authUser.phoneNumber ?? ''),
          role: roleString == 'admin' ? UserRole.admin : UserRole.staff,
        );
      });
    },
    loading: () => Stream.value(null),
    error: (error, stack) => Stream.value(null),
  );
});

/// Legacy alias — prefer [currentUserProvider].
final firebaseAuthUserProvider = currentUserProvider;

final currentUserUidProvider = Provider<String?>((ref) {
  return ref.watch(currentUserProvider).valueOrNull?.uid;
});

final currentUserDocProvider = StreamProvider<DocumentSnapshot<Map<String, dynamic>>?>((ref) {
  final authAsync = ref.watch(currentUserProvider);
  final firestoreService = ref.watch(firestoreServiceProvider);
  return authAsync.when(
    data: (auth) {
      if (auth == null) return const Stream.empty();
      return firestoreService.watchUser(auth.uid);
    },
    loading: () => const Stream.empty(),
    error: (_, _) => const Stream.empty(),
  );
});

final currentUserRoleProvider = Provider<String?>((ref) {
  return ref
      .watch(roleProvider)
      .when(
        data: (role) => role == UserRole.admin ? 'admin' : 'staff',
        loading: () => null,
        error: (_, _) => null,
      );
});

final currentUserDataProvider = Provider<Map<String, dynamic>?>((ref) {
  return ref
      .watch(currentUserDocProvider)
      .when(
        data: (snap) {
          if (snap == null || !snap.exists) return null;
          return snap.data();
        },
        loading: () => null,
        error: (_, _) => null,
      );
});

/// Legacy alias — prefer [currentUserWithFirestoreProvider].
final currentUserAsyncProvider = currentUserWithFirestoreProvider;

final currentUserNameProvider = Provider<String?>((ref) {
  return ref.watch(currentUserDataProvider)?['name'] as String?;
});

final currentUserEmailProvider = Provider<String?>((ref) {
  return ref.watch(currentUserDataProvider)?['email'] as String?;
});

final currentUserActiveProvider = Provider<bool?>((ref) {
  final data = ref.watch(currentUserDataProvider);
  return data?['active'] as bool? ?? data?['isActive'] as bool?;
});

// NOTE: firestoreServiceProvider is defined in lib/core/services/firestore_service.dart
// Import it from there instead of defining it here to avoid conflicts.

/// Riverpod provider that provides comprehensive user permissions.
///
/// This provider aggregates all user permissions into a single [UserPermissions]
/// object, making it easy to check multiple permissions at once. It combines
/// the user's role information to determine what actions they can perform
/// in the application.
///
/// Returns a [Provider<UserPermissions>] containing all permission flags
/// for the current user.
///
/// Usage:
/// ```dart
/// final permissions = ref.watch(userPermissionsProvider);
/// if (permissions.canCreateEnquiries) {
///   return FloatingActionButton(
///     onPressed: () => createEnquiry(),
///     child: Icon(Icons.add),
///   );
/// }
///
/// if (permissions.canViewAnalytics) {
///   return AnalyticsWidget();
/// }
/// ```
final userPermissionsProvider = Provider<UserPermissions>((ref) {
  final isAdmin = ref.watch(isAdminProvider);
  final isStaff = ref.watch(isStaffProvider);

  return UserPermissions(
    canViewEnquiries: isAdmin || isStaff,
    // Staff may create self-assigned New enquiries (firestore.rules staff create).
    canCreateEnquiries: isAdmin || isStaff,
    // Mirrors firestore.rules: admins update any enquiry; staff update fields on
    // enquiries assigned to them (see [UserPermissions.canEditEnquiry]).
    canEditEnquiries: isAdmin || isStaff,
    canEditAllEnquiries: isAdmin,
    // Staff open the edit form on their own enquiries (no money / assignee / quotes).
    canOpenEditForm: isAdmin || isStaff,
    canDeleteEnquiries: isAdmin,
    canViewAnalytics: isAdmin,
    canManageUsers: isAdmin,
  );
});

/// Immutable class representing user permissions in the application.
///
/// This class encapsulates all the permissions a user has within the
/// system. It provides a clean way to check what actions a user can
/// perform without having to check multiple role-based conditions
/// throughout the codebase.
///
/// Permissions are determined based on the user's role:
/// - **Admin users** have all permissions enabled
/// - **Staff users** have limited permissions (view assigned enquiries, update their
///   status and functions)
/// - **Unauthenticated users** have no permissions
///
/// Example usage:
/// ```dart
/// final permissions = UserPermissions(
///   canViewEnquiries: true,
///   canCreateEnquiries: true,
///   canEditEnquiries: false,
///   canDeleteEnquiries: false,
///   canViewAnalytics: false,
///   canManageUsers: false,
/// );
///
/// if (permissions.canCreateEnquiries) {
///   // Show create enquiry button
/// }
///
/// if (permissions.canViewAnalytics) {
///   // Show analytics dashboard
/// }
/// ```
class UserPermissions {
  /// Creates a [UserPermissions] instance with the specified permission flags.
  ///
  /// All parameters are required and should be set based on the user's
  /// role and specific permissions granted to them.
  ///
  /// Parameters:
  /// - [canViewEnquiries]: Whether the user can view enquiry lists and details
  /// - [canCreateEnquiries]: Whether the user can create new enquiries
  /// - [canEditEnquiries]: Whether the user can modify existing enquiries
  /// - [canDeleteEnquiries]: Whether the user can delete enquiries
  /// - [canViewAnalytics]: Whether the user can access analytics and reports
  /// - [canManageUsers]: Whether the user can manage other users
  const UserPermissions({
    required this.canViewEnquiries,
    required this.canCreateEnquiries,
    required this.canEditEnquiries,
    required this.canDeleteEnquiries,
    required this.canViewAnalytics,
    required this.canManageUsers,
    this.canEditAllEnquiries = false,
    this.canOpenEditForm = false,
  });

  /// Whether the user can view enquiry lists and details.
  ///
  /// This permission allows users to:
  /// - View the main enquiry dashboard
  /// - See enquiry details and information
  /// - Access enquiry history and status
  ///
  /// Typically granted to both admin and staff users.
  final bool canViewEnquiries;

  /// Whether the user can create new enquiries.
  ///
  /// This permission allows users to:
  /// - Add new customer enquiries
  /// - Fill out enquiry forms
  /// - Submit enquiry data to the system
  ///
  /// Admins and staff (staff: self-assigned New only — firestore.rules).
  final bool canCreateEnquiries;

  /// Whether the user may update enquiries they can act on (firestore.rules):
  /// admins any enquiry; staff non-money fields on enquiries assigned to them.
  /// Use [canEditEnquiry] for a specific enquiry.
  final bool canEditEnquiries;

  /// Admin: may update every enquiry, not only assigned ones.
  final bool canEditAllEnquiries;

  /// May open the enquiry edit form (staff: own enquiries, no money/assignee/quotes).
  final bool canOpenEditForm;

  /// Whether the user may update status / functions of the enquiry assigned to
  /// [assignedTo], when signed in as [currentUid].
  bool canEditEnquiry({String? assignedTo, String? currentUid}) =>
      canEditAllEnquiries ||
      (canEditEnquiries && assignedTo != null && assignedTo.isNotEmpty && assignedTo == currentUid);

  /// Whether the user can delete enquiries.
  ///
  /// This permission allows users to:
  /// - Remove enquiries from the system
  /// - Permanently delete enquiry records
  /// - Clean up duplicate or invalid entries
  ///
  /// Typically restricted to admin users only.
  final bool canDeleteEnquiries;

  /// Whether the user can access analytics and reports.
  ///
  /// This permission allows users to:
  /// - View performance metrics
  /// - Access business intelligence dashboards
  /// - Generate reports and insights
  /// - Monitor system usage statistics
  ///
  /// Typically restricted to admin users only.
  final bool canViewAnalytics;

  /// Whether the user can manage other users.
  ///
  /// This permission allows users to:
  /// - Create new user accounts
  /// - Modify user roles and permissions
  /// - Deactivate user accounts
  /// - Manage user access levels
  ///
  /// Typically restricted to admin users only.
  final bool canManageUsers;
}
