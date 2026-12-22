import 'package:homeops_shared/homeops_shared.dart';

import 'format.dart';

int? _i(Object? v) => v is int ? v : (v is num ? v.toInt() : int.tryParse('${v ?? ''}'));
double _d(Object? v) => v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0);
double? _dn(Object? v) => v == null ? null : _d(v);
List<String> _strs(Object? v) =>
    v is List ? v.map((e) => e.toString()).toList() : const [];

class Occurrence {
  final String id;
  final String billId;
  final DateTime dueDate;
  final int? expectedCents;
  final int? paidCents;
  final DateTime? paidAt;
  final String status;
  final String displayStatus;
  final String? paymentMethod;
  final String? reference;
  final String? billName;
  final String? currency;

  /// Units consumed as printed on the bill (kWh, kL, …).
  final double? units;
  final String? note;

  const Occurrence({
    required this.id,
    required this.billId,
    required this.dueDate,
    this.expectedCents,
    this.paidCents,
    this.paidAt,
    required this.status,
    required this.displayStatus,
    this.paymentMethod,
    this.reference,
    this.billName,
    this.currency,
    this.units,
    this.note,
  });

  bool get isPaid => status == 'paid';
  /// A part-paid occurrence past its due date is still overdue.
  bool get isOverdue =>
      displayStatus == 'overdue' ||
      (isPartial && Dates.isBeforeDate(dueDate, DateTime.now()));
  bool get isPartial => status == 'partial';

  factory Occurrence.fromJson(Map<String, dynamic> j) => Occurrence(
        id: j['id'].toString(),
        billId: j['bill_id'].toString(),
        dueDate: parseDateOnly(j['due_date']) ?? DateTime.now(),
        expectedCents: _i(j['expected_amount_cents']),
        paidCents: _i(j['paid_amount_cents']),
        paidAt: parseDateOnly(j['paid_at']),
        status: j['status'].toString(),
        displayStatus: j['display_status'].toString(),
        paymentMethod: j['payment_method'] as String?,
        reference: j['reference'] as String?,
        billName: j['bill_name'] as String?,
        currency: j['currency'] as String?,
        units: _dn(j['units']),
        note: j['note'] as String?,
      );
}

class LastPaid {
  final DateTime? paidAt;
  final int? amountCents;
  final String currency;
  final DateTime? dueDate;
  final String? paymentMethod;
  final String? paidBy;
  const LastPaid({
    this.paidAt,
    this.amountCents,
    required this.currency,
    this.dueDate,
    this.paymentMethod,
    this.paidBy,
  });
}

class Bill {
  final String id;
  final String name;
  final String? provider;
  final int intervalMonths;
  final int anchorDay;
  final int? expectedCents;
  final String currency;
  final List<int> reminderLeadDays;
  final bool isActive;
  final LastPaid? lastPaid;
  final Occurrence? nextOccurrence;
  final List<Occurrence> history;
  final String? unit;
  final String? categoryId;
  final bool isArchived;

  const Bill({
    required this.id,
    required this.name,
    this.provider,
    required this.intervalMonths,
    required this.anchorDay,
    this.expectedCents,
    required this.currency,
    this.reminderLeadDays = const [7, 1, 0],
    this.isActive = true,
    this.lastPaid,
    this.nextOccurrence,
    this.history = const [],
    this.unit,
    this.categoryId,
    this.isArchived = false,
  });

  factory Bill.fromJson(Map<String, dynamic> j) {
    LastPaid? lp;
    final rawLp = j['last_paid'];
    if (rawLp is Map) {
      final m = rawLp.cast<String, dynamic>();
      lp = LastPaid(
        paidAt: parseDateOnly(m['paid_at']),
        amountCents: _i(m['paid_amount_cents']),
        currency: (m['currency'] ?? j['currency'] ?? 'INR').toString(),
        dueDate: parseDateOnly(m['due_date']),
        paymentMethod: m['payment_method'] as String?,
        paidBy: m['paid_by']?.toString(),
      );
    }
    Occurrence? next;
    final rawNext = j['next_occurrence'];
    if (rawNext is Map) next = Occurrence.fromJson(rawNext.cast<String, dynamic>());
    final hist = (j['history'] as List?)
            ?.map((e) => Occurrence.fromJson((e as Map).cast<String, dynamic>()))
            .toList() ??
        const <Occurrence>[];
    return Bill(
      unit: j['unit'] as String?,
      categoryId: j['category_id']?.toString(),
      isArchived: j['archived_at'] != null,
      id: j['id'].toString(),
      name: j['name'].toString(),
      provider: j['provider'] as String?,
      intervalMonths: _i(j['interval_months']) ?? 1,
      anchorDay: _i(j['anchor_day']) ?? 1,
      expectedCents: _i(j['expected_amount_cents']),
      currency: (j['currency'] ?? 'INR').toString(),
      reminderLeadDays:
          (j['reminder_lead_days'] as List?)?.map((e) => _i(e) ?? 0).toList() ??
              const [7, 1, 0],
      isActive: j['is_active'] == true,
      lastPaid: lp,
      nextOccurrence: next,
      history: hist,
    );
  }
}

class GroceryBatch {
  final String id;
  final double quantity;
  final DateTime? expiryDate;
  final DateTime? purchasedAt;

  const GroceryBatch({
    required this.id,
    required this.quantity,
    this.expiryDate,
    this.purchasedAt,
  });

  factory GroceryBatch.fromJson(Map<String, dynamic> j) => GroceryBatch(
        id: j['id'].toString(),
        quantity: _d(j['quantity']),
        expiryDate: parseDateOnly(j['expiry_date']),
        purchasedAt: parseDateTime(j['purchased_at']),
      );
}

class TrendPoint {
  final String month; // yyyy-MM
  final int totalCents;
  final int count;
  final double? units;
  const TrendPoint({required this.month, required this.totalCents, required this.count, this.units});

  factory TrendPoint.fromJson(Map<String, dynamic> j) => TrendPoint(
        month: j['month'].toString(),
        totalCents: _i(j['total_cents']) ?? 0,
        count: _i(j['count']) ?? 0,
        units: _dn(j['units']),
      );
}

class ReceiptFile {
  final String id;
  final String filename;
  final String contentType;
  final int sizeBytes;
  final DateTime? createdAt;

  const ReceiptFile({
    required this.id,
    required this.filename,
    required this.contentType,
    required this.sizeBytes,
    this.createdAt,
  });

  factory ReceiptFile.fromJson(Map<String, dynamic> j) => ReceiptFile(
        id: j['id'].toString(),
        filename: j['filename'].toString(),
        contentType: j['content_type'].toString(),
        sizeBytes: _i(j['size_bytes']) ?? 0,
        createdAt: parseDateTime(j['created_at']),
      );
}

class GroceryItem {
  final String id;
  final String name;
  final String location;
  final String unit;
  final double quantity;
  final double? lowStockThreshold;
  final bool isLowStock;
  final DateTime? expiryDate;
  final String expiryStatus;
  final int? daysToExpiry;
  final List<GroceryBatch> batches;

  const GroceryItem({
    required this.id,
    required this.name,
    required this.location,
    required this.unit,
    required this.quantity,
    this.lowStockThreshold,
    required this.isLowStock,
    this.expiryDate,
    required this.expiryStatus,
    this.daysToExpiry,
    this.batches = const [],
  });

  String get qtyLabel => '${formatQty(quantity)} $unit';

  factory GroceryItem.fromJson(Map<String, dynamic> j) => GroceryItem(
        id: j['id'].toString(),
        name: j['name'].toString(),
        location: j['location'].toString(),
        unit: j['unit'].toString(),
        quantity: _d(j['quantity']),
        lowStockThreshold: _dn(j['low_stock_threshold']),
        isLowStock: j['is_low_stock'] == true,
        expiryDate: parseDateOnly(j['expiry_date']),
        expiryStatus: j['expiry_status'].toString(),
        daysToExpiry: _i(j['days_to_expiry']),
        batches: (j['batches'] as List? ?? const [])
            .map((e) => GroceryBatch.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class ShoppingItem {
  final String id;
  final String listId;
  final String? groceryItemId;
  final String name;
  final double? quantityNeeded;
  final String? unit;
  final bool checked;

  const ShoppingItem({
    required this.id,
    required this.listId,
    this.groceryItemId,
    required this.name,
    this.quantityNeeded,
    this.unit,
    required this.checked,
  });

  factory ShoppingItem.fromJson(Map<String, dynamic> j) => ShoppingItem(
        id: j['id'].toString(),
        listId: j['list_id'].toString(),
        groceryItemId: j['grocery_item_id']?.toString(),
        name: j['name'].toString(),
        quantityNeeded: _dn(j['quantity_needed']),
        unit: j['unit'] as String?,
        checked: j['checked'] == true,
      );
}

class ShoppingList {
  final String id;
  final String name;
  final String status;
  final List<ShoppingItem> items;
  const ShoppingList({
    required this.id,
    required this.name,
    required this.status,
    required this.items,
  });

  factory ShoppingList.fromJson(Map<String, dynamic> j) => ShoppingList(
        id: j['id'].toString(),
        name: j['name'].toString(),
        status: j['status'].toString(),
        items: (j['items'] as List? ?? const [])
            .map((e) => ShoppingItem.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class Reminder {
  final String id;
  final String kind;
  final String title;
  final String? body;
  final DateTime? scheduledFor;
  final String status;
  final DateTime? snoozedUntil;
  final String? assignedTo;

  const Reminder({
    required this.id,
    required this.kind,
    required this.title,
    this.body,
    this.scheduledFor,
    required this.status,
    this.snoozedUntil,
    this.assignedTo,
  });

  factory Reminder.fromJson(Map<String, dynamic> j) => Reminder(
        id: j['id'].toString(),
        kind: j['kind'].toString(),
        title: j['title'].toString(),
        body: j['body'] as String?,
        scheduledFor: parseDateTime(j['scheduled_for']),
        status: j['status'].toString(),
        snoozedUntil: parseDateTime(j['snoozed_until']),
        assignedTo: j['assigned_to']?.toString(),
      );
}

class Note {
  final String id;
  final String title;
  final String body;
  final bool pinned;
  final List<String> tags;
  final String authorId;
  final DateTime? updatedAt;

  const Note({
    required this.id,
    required this.title,
    required this.body,
    required this.pinned,
    required this.tags,
    required this.authorId,
    this.updatedAt,
  });

  factory Note.fromJson(Map<String, dynamic> j) => Note(
        id: j['id'].toString(),
        title: j['title'].toString(),
        body: j['body'].toString(),
        pinned: j['pinned'] == true,
        tags: _strs(j['tags']),
        authorId: j['author_id'].toString(),
        updatedAt: parseDateTime(j['updated_at']),
      );
}

/// One bill with when it was last paid and what is due next.
class BillOverview {
  final String billId;
  final String name;
  final String? category;
  final String currency;
  final String? unit;
  final DateTime? lastPaidAt;
  final int? lastPaidCents;
  final double? lastUnits;
  final DateTime? nextDue;
  final int? nextCents;

  const BillOverview({
    required this.billId,
    required this.name,
    this.category,
    this.currency = 'INR',
    this.unit,
    this.lastPaidAt,
    this.lastPaidCents,
    this.lastUnits,
    this.nextDue,
    this.nextCents,
  });

  factory BillOverview.fromJson(Map<String, dynamic> j) => BillOverview(
        billId: j['bill_id'].toString(),
        name: j['name'].toString(),
        category: j['category'] as String?,
        currency: (j['currency'] ?? 'INR').toString(),
        unit: j['unit'] as String?,
        lastPaidAt: parseDateOnly(j['last_paid_at']),
        lastPaidCents: _i(j['last_paid_cents']),
        lastUnits: _dn(j['last_units']),
        nextDue: parseDateOnly(j['next_due']),
        nextCents: _i(j['next_amount_cents']),
      );
}

/// One bill on the dashboard's "Due soon": its next unpaid due date, with
/// whatever is already overdue added on, so it never lists a bill twice.
class BillDue {
  final String billId;
  final String name;
  final String currency;
  final DateTime? nextDue;
  final int? nextCents;

  /// Part of the next due that an earlier overpayment already covers.
  final int nextCarriedCents;
  final int overdueCount;
  final DateTime? overdueSince;
  final int overdueCents;

  const BillDue({
    required this.billId,
    required this.name,
    this.currency = 'INR',
    this.nextDue,
    this.nextCents,
    this.nextCarriedCents = 0,
    this.overdueCount = 0,
    this.overdueSince,
    this.overdueCents = 0,
  });

  bool get hasOverdue => overdueCount > 0;

  /// What to pay now: the next amount plus the overdue part. Null when no
  /// amount is known for either.
  int? get totalCents =>
      nextCents == null && overdueCents == 0 ? null : (nextCents ?? 0) + overdueCents;

  /// The date the row sorts and is labelled by.
  DateTime? get dueDate => nextDue ?? overdueSince;

  factory BillDue.fromJson(Map<String, dynamic> j) => BillDue(
        billId: j['bill_id'].toString(),
        name: (j['bill_name'] ?? 'Bill').toString(),
        currency: (j['currency'] ?? 'INR').toString(),
        nextDue: parseDateOnly(j['next_due']),
        nextCents: _i(j['next_cents']),
        nextCarriedCents: _i(j['next_carried_cents']) ?? 0,
        overdueCount: _i(j['overdue_count']) ?? 0,
        overdueSince: parseDateOnly(j['overdue_since']),
        overdueCents: _i(j['overdue_cents']) ?? 0,
      );

  /// For a server that does not send `bills_due` yet: the same grouping from
  /// its list of unpaid occurrences (oldest first).
  static List<BillDue> group(List<Occurrence> unpaid) {
    int unpaidPart(Occurrence o) {
      final left = (o.expectedCents ?? 0) - (o.paidCents ?? 0);
      return left > 0 ? left : 0;
    }

    final byBill = <String, List<Occurrence>>{};
    for (final o in unpaid) {
      byBill.putIfAbsent(o.billId, () => []).add(o);
    }
    BillDue one(List<Occurrence> list) {
      final late = list.where((o) => o.isOverdue).toList();
      final next = list.where((o) => !o.isOverdue).firstOrNull;
      return BillDue(
        billId: list.first.billId,
        name: list.first.billName ?? 'Bill',
        currency: list.first.currency ?? 'INR',
        nextDue: next?.dueDate,
        nextCents: next == null || next.expectedCents == null ? null : unpaidPart(next),
        overdueCount: late.length,
        overdueSince: late.isEmpty ? null : late.first.dueDate,
        overdueCents: late.fold(0, (sum, o) => sum + unpaidPart(o)),
      );
    }

    final out = [for (final list in byBill.values) one(list)];
    out.sort((a, b) {
      if (a.hasOverdue != b.hasOverdue) return a.hasOverdue ? -1 : 1;
      return a.dueDate!.compareTo(b.dueDate!);
    });
    return out;
  }
}

class Dashboard {
  final Map<String, int> counts;
  final List<Occurrence> upcomingBills;
  final List<BillDue>? _billsDue;
  final List<Occurrence> recentPayments;
  final DateTime? today;
  final List<BillOverview> billsOverview;

  const Dashboard({
    required this.counts,
    required this.upcomingBills,
    required this.recentPayments,
    this.today,
    this.billsOverview = const [],
    List<BillDue>? billsDue,
    // ignore: prefer_initializing_formals
  }) : _billsDue = billsDue;

  int count(String k) => counts[k] ?? 0;

  /// One entry per bill for "Due soon".
  List<BillDue> get billsDue => _billsDue ?? BillDue.group(upcomingBills);

  factory Dashboard.fromJson(Map<String, dynamic> j) {
    final rawCounts = (j['counts'] as Map?)?.cast<String, dynamic>() ?? {};
    return Dashboard(
      counts: rawCounts.map((k, v) => MapEntry(k, _i(v) ?? 0)),
      today: parseDateOnly(j['today']),
      upcomingBills: (j['upcoming_bills'] as List? ?? const [])
          .map((e) => Occurrence.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
      recentPayments: (j['recent_payments'] as List? ?? const [])
          .map((e) => Occurrence.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
      billsOverview: (j['bills_overview'] as List? ?? const [])
          .map((e) => BillOverview.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
      billsDue: j['bills_due'] is List
          ? (j['bills_due'] as List)
              .map((e) => BillDue.fromJson((e as Map).cast<String, dynamic>()))
              .toList()
          : null,
    );
  }
}

class Member {
  final String id;
  final String email;
  final String displayName;
  final String role;
  final bool isActive;
  final bool telegramLinked;

  const Member({
    required this.id,
    required this.email,
    required this.displayName,
    required this.role,
    required this.isActive,
    required this.telegramLinked,
  });

  factory Member.fromJson(Map<String, dynamic> j) => Member(
        id: j['id'].toString(),
        email: j['email'].toString(),
        displayName: j['display_name'].toString(),
        role: j['role'].toString(),
        isActive: j['is_active'] == true,
        telegramLinked: j['telegram_linked'] == true,
      );
}

class ServerHost {
  final String id;
  final String name;
  final String hostname;
  final DateTime? lastSeenAt;
  final DateTime? lastSnapshotAt;
  final bool stale;
  const ServerHost({
    required this.id,
    required this.name,
    required this.hostname,
    this.lastSeenAt,
    this.lastSnapshotAt,
    required this.stale,
  });

  factory ServerHost.fromJson(Map<String, dynamic> j) => ServerHost(
        id: j['id'].toString(),
        name: j['name'].toString(),
        hostname: j['hostname'].toString(),
        lastSeenAt: parseDateTime(j['agent_last_seen_at']),
        lastSnapshotAt: parseDateTime(j['last_snapshot_at']),
        stale: j['stale'] == true,
      );
}

class ServerService {
  final String id;
  final String hostName;
  final String composeProject;
  final String serviceName;
  final String? containerName;
  final String? image;
  final String status;
  final String? health;
  final double? cpuPercent;
  final int? memBytes;
  final DateTime? snapshotAt;
  final bool stale;

  /// Whether the server's allow-list lets this service be started or stopped.
  final bool actionable;

  const ServerService({
    required this.id,
    required this.hostName,
    required this.composeProject,
    required this.serviceName,
    this.containerName,
    this.image,
    required this.status,
    this.health,
    this.cpuPercent,
    this.memBytes,
    this.snapshotAt,
    required this.stale,
    this.actionable = true,
  });

  bool get isRunning => status == 'running';
  bool get isDown => !isRunning || health == 'unhealthy';

  factory ServerService.fromJson(Map<String, dynamic> j) => ServerService(
        id: j['id'].toString(),
        hostName: j['host_name'].toString(),
        composeProject: j['compose_project'].toString(),
        serviceName: j['service_name'].toString(),
        containerName: j['container_name'] as String?,
        image: j['image'] as String?,
        status: j['status'].toString(),
        health: j['health'] as String?,
        cpuPercent: _dn(j['cpu_percent']),
        memBytes: _i(j['mem_bytes']),
        snapshotAt: parseDateTime(j['snapshot_at']),
        stale: j['stale'] == true,
        actionable: j['actionable'] != false,
      );
}

class ProfileMembership {
  final String householdId;
  final String householdName;
  final String role;
  final String timezone;
  final String currency;
  const ProfileMembership({
    required this.householdId,
    required this.householdName,
    required this.role,
    required this.timezone,
    required this.currency,
  });

  factory ProfileMembership.fromJson(Map<String, dynamic> j) =>
      ProfileMembership(
        householdId: j['id'].toString(),
        householdName: j['name'].toString(),
        role: j['role'].toString(),
        timezone: j['timezone'].toString(),
        currency: j['currency'].toString(),
      );
}

class ProfileData {
  final String id;
  final String email;
  final String displayName;
  final String? timezone;
  final bool isActive;
  final DateTime? createdAt;
  final List<ProfileMembership> memberships;

  const ProfileData({
    required this.id,
    required this.email,
    required this.displayName,
    this.timezone,
    required this.isActive,
    this.createdAt,
    required this.memberships,
  });

  String get initials {
    final parts =
        displayName.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) {
      return email.isNotEmpty ? email[0].toUpperCase() : '?';
    }
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }

  String? get primaryRole =>
      memberships.isEmpty ? null : memberships.first.role;

  factory ProfileData.fromJson(Map<String, dynamic> j) => ProfileData(
        id: j['id'].toString(),
        email: j['email'].toString(),
        displayName: j['display_name'].toString(),
        timezone: j['timezone'] as String?,
        isActive: j['is_active'] == true,
        createdAt: parseDateTime(j['created_at']),
        memberships: (j['memberships'] as List? ?? const [])
            .map((e) =>
                ProfileMembership.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class Household {
  final String id;
  final String name;
  final String timezone;
  final String defaultCurrency;
  const Household({
    required this.id,
    required this.name,
    required this.timezone,
    required this.defaultCurrency,
  });

  factory Household.fromJson(Map<String, dynamic> j) => Household(
        id: j['id'].toString(),
        name: j['name'].toString(),
        timezone: j['timezone'].toString(),
        defaultCurrency: j['default_currency'].toString(),
      );
}
