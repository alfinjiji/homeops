import 'package:homeops_shared/homeops_shared.dart';
import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';

const _locations = {'pantry', 'fridge', 'freezer', 'other'};

class GroceryHandler {
  final Db db;
  final AuthService auth;
  GroceryHandler(this.db, this.auth);

  Future<DateTime> _today(String householdId) async {
    final h = await auth.householdRow(householdId);
    return householdToday(h['timezone'].toString(), DateTime.now().toUtc());
  }

  Map<String, Object?> itemJson(Map<String, Object?> r, DateTime today) {
    final qty = asDouble(r['quantity']) ?? 0;
    final threshold = asDouble(r['low_stock_threshold']);
    final expiry = asDate(r['expiry_date']);
    String expiryStatus = 'none';
    int? daysToExpiry;
    if (expiry != null) {
      daysToExpiry = Dates.daysBetween(today, expiry);
      if (daysToExpiry < 0) {
        expiryStatus = 'expired';
      } else if (daysToExpiry <= 3) {
        expiryStatus = 'expiring_soon';
      } else {
        expiryStatus = 'ok';
      }
    }
    return {
      'id': r['id'].toString(),
      'household_id': r['household_id'].toString(),
      'category_id': r['category_id']?.toString(),
      'name': r['name'],
      'location': r['location'],
      'unit': r['unit'],
      'quantity': qty,
      'low_stock_threshold': threshold,
      'is_low_stock': threshold != null && qty < threshold,
      'expiry_date': expiry == null ? null : isoDate(expiry),
      'expiry_status': expiryStatus,
      'days_to_expiry': daysToExpiry,
      'notes': r['notes'],
    };
  }

  Map<String, Object?> batchJson(Map<String, Object?> r) => {
        'id': r['id'].toString(),
        'grocery_item_id': r['grocery_item_id'].toString(),
        'quantity': asDouble(r['quantity']) ?? 0,
        'expiry_date':
            asDate(r['expiry_date']) == null ? null : isoDate(asDate(r['expiry_date'])),
        'purchased_at': asDateTime(r['purchased_at'])?.toIso8601String(),
        'note': r['note'],
      };

  Future<List<Map<String, Object?>>> batchesOf(String itemId) async {
    final rows = await db.query('''
      SELECT * FROM grocery_batches WHERE grocery_item_id=@i
      ORDER BY expiry_date ASC NULLS LAST, purchased_at ASC
    ''', {'i': itemId});
    return rows.map(batchJson).toList();
  }

  Future<Map<String, Object?>> itemJsonFull(
      Map<String, Object?> r, DateTime today) async {
    final base = itemJson(r, today);
    base['batches'] = await batchesOf(r['id'].toString());
    return base;
  }

  Future<Map<String, Object?>> _item(String id, String hid) async {
    final r = await db.queryOne(
        'SELECT * FROM grocery_items WHERE id=@id AND household_id=@h AND archived_at IS NULL',
        {'id': id, 'h': hid});
    if (r == null) throw ApiException.notFound('grocery item not found');
    return r;
  }

  Future<void> _checkCategory(String? catId, String hid) async {
    if (catId == null) return;
    final r = await db.queryOne(
        'SELECT id FROM categories WHERE id=@id AND household_id=@h AND kind=@k',
        {'id': catId, 'h': hid, 'k': 'grocery'});
    if (r == null) throw ApiException.unprocessable('unknown grocery category');
  }

  String _location(Map<String, Object?> b) {
    final loc = reqString(b, 'location');
    if (!_locations.contains(loc)) {
      throw ApiException.unprocessable('location must be one of $_locations');
    }
    return loc;
  }

  Future<Response> list(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final today = await _today(hid);
    final page = Page.fromRequest(req);
    final loc = req.url.queryParameters['location'];
    final q = (req.url.queryParameters['q'] ?? '').trim();
    final rows = await db.query('''
      SELECT * FROM grocery_items
      WHERE household_id=@h AND archived_at IS NULL
        AND (@loc::text IS NULL OR location=@loc::text)
        AND (@q::text = '' OR name ILIKE @qp)
      ORDER BY location, name
      LIMIT @lim OFFSET @off
    ''', {
      'h': hid, 'loc': loc, 'q': q,
      'qp': '%${q.replaceAll('%', r'\%').replaceAll('_', r'\_')}%',
      'lim': page.limit + 1, 'off': page.offset,
    });
    final items = <Object?>[];
    for (final r in rows) {
      items.add(await itemJsonFull(r, today));
    }
    return jsonOk(page.envelope(items, rows.length));
  }

  Future<Response> create(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final today = await _today(hid);
    final name = reqString(b, 'name');
    final location = _location(b);
    final unit = reqString(b, 'unit');
    final qty = optNum(b, 'quantity') ?? 0;
    if (qty < 0) throw ApiException.unprocessable('quantity must be >= 0');
    final threshold = optNum(b, 'low_stock_threshold');
    if (threshold != null && threshold < 0) {
      throw ApiException.unprocessable('low_stock_threshold must be >= 0');
    }
    final expiry = b['expiry_date'] == null
        ? null
        : parseBodyDate(b['expiry_date'], 'expiry_date');
    final catId = optString(b, 'category_id');
    await _checkCategory(catId, hid);
    final dup = await db.queryOne('''
      SELECT id FROM grocery_items
      WHERE household_id=@h AND lower(name)=lower(@n) AND location=@l AND archived_at IS NULL
    ''', {'h': hid, 'n': name, 'l': location});
    if (dup != null) {
      throw ApiException.conflict('item with this name already exists in $location');
    }
    late Map<String, Object?> row;
    await db.transaction<void>((tx) async {
      final ins = await tx.queryOne('''
        INSERT INTO grocery_items(household_id, category_id, name, location, unit,
          quantity, low_stock_threshold, expiry_date, notes)
        VALUES (@h,@cat,@name,@loc,@unit,@qty,@thr,@exp,@notes) RETURNING *
      ''', {
        'h': hid, 'cat': catId, 'name': name, 'loc': location, 'unit': unit,
        'qty': qty, 'thr': threshold, 'exp': expiry, 'notes': optString(b, 'notes'),
      });
      row = ins!;
      if (qty != 0) {
        final batch = await tx.queryOne('''
          INSERT INTO grocery_batches(grocery_item_id, quantity, expiry_date)
          VALUES (@i,@q,@exp) RETURNING id
        ''', {'i': row['id'].toString(), 'q': qty, 'exp': expiry});
        await tx.execute('''
          INSERT INTO stock_movements(grocery_item_id, delta, kind, actor_id, batch_id, note)
          VALUES (@i,@d,'restock',@a,@batch,@n)
        ''', {
          'i': row['id'].toString(), 'd': qty, 'a': user.id,
          'batch': batch!['id'].toString(), 'n': 'initial stock',
        });
      }
    });
    return jsonOk(await itemJsonFull(row, today), status: 201);
  }

  Future<Response> getOne(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final today = await _today(hid);
    return jsonOk(await itemJsonFull(await _item(id, hid), today));
  }

  Future<Response> patch(Request req, AuthUser user, String id) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final today = await _today(hid);
    final cur = await _item(id, hid);
    final sets = <String>{};
    final params = <String, Object?>{'id': id};
    void setField(String col, Object? val, String p) {
      sets.add('$col=@$p');
      params[p] = val;
    }

    if (b.containsKey('name')) setField('name', reqString(b, 'name'), 'name');
    if (b.containsKey('location')) setField('location', _location(b), 'loc');
    if (b.containsKey('unit')) setField('unit', reqString(b, 'unit'), 'unit');
    if (b.containsKey('notes')) setField('notes', optString(b, 'notes'), 'notes');
    if (b.containsKey('low_stock_threshold')) {
      final t = optNum(b, 'low_stock_threshold');
      if (t != null && t < 0) throw ApiException.unprocessable('threshold must be >= 0');
      setField('low_stock_threshold', t, 'thr');
    }
    if (b.containsKey('expiry_date')) {
      setField('expiry_date',
          b['expiry_date'] == null ? null : parseBodyDate(b['expiry_date'], 'expiry_date'), 'exp');
    }
    if (b.containsKey('category_id')) {
      final cat = optString(b, 'category_id');
      await _checkCategory(cat, hid);
      setField('category_id', cat, 'cat');
    }
    if (sets.isEmpty) throw ApiException.badRequest('no fields to update');
    final newName = (params['name'] as String?) ?? cur['name'].toString();
    final newLoc = (params['loc'] as String?) ?? cur['location'].toString();
    final dup = await db.queryOne('''
      SELECT id FROM grocery_items
      WHERE household_id=@h AND lower(name)=lower(@n) AND location=@l
        AND archived_at IS NULL AND id <> @id
    ''', {'h': hid, 'n': newName, 'l': newLoc, 'id': id});
    if (dup != null) throw ApiException.conflict('duplicate item name in location');
    final rows = await db.query(
        'UPDATE grocery_items SET ${sets.join(', ')} WHERE id=@id RETURNING *', params);
    if (b.containsKey('expiry_date')) {
      // Keep the earliest batch in sync with the item-level expiry patch.
      final batch = await db.queryOne('''
        SELECT id FROM grocery_batches WHERE grocery_item_id=@i
        ORDER BY (quantity > 0) DESC, expiry_date ASC NULLS LAST, purchased_at ASC
        LIMIT 1
      ''', {'i': id});
      if (batch != null) {
        await db.query('UPDATE grocery_batches SET expiry_date=@e WHERE id=@bid',
            {'e': params['exp'], 'bid': batch['id'].toString()});
      }
    }
    return jsonOk(await itemJsonFull(rows.first, today));
  }

  Future<Response> archive(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    await _item(id, hid);
    await db.query('UPDATE grocery_items SET archived_at=now() WHERE id=@id',
        {'id': id});
    return jsonOk({'id': id, 'archived': true});
  }

  Map<String, Object?> movementJson(Map<String, Object?> r) => {
        'id': r['id'].toString(),
        'grocery_item_id': r['grocery_item_id'].toString(),
        'delta': asDouble(r['delta']),
        'kind': r['kind'],
        'actor_id': r['actor_id'].toString(),
        'shopping_item_id': r['shopping_item_id']?.toString(),
        'batch_id': r['batch_id']?.toString(),
        'note': r['note'],
        'created_at': asDateTime(r['created_at'])?.toIso8601String(),
      };

  Future<Response> movements(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    await _item(id, hid);
    final page = Page.fromRequest(req);
    final rows = await db.query('''
      SELECT * FROM stock_movements WHERE grocery_item_id=@i
      ORDER BY created_at DESC LIMIT @lim OFFSET @off
    ''', {'i': id, 'lim': page.limit + 1, 'off': page.offset});
    return jsonOk(page.envelope(
        rows.map(movementJson).toList(), rows.length));
  }

  Future<Response> batches(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    await _item(id, hid);
    return jsonOk({'items': await batchesOf(id)});
  }

  /// Batch-aware transactional stock change (task 3.1a):
  /// - positive delta: adds to [batchId] (optionally setting its expiry),
  ///   else creates a new batch when [expiryDate] is given, else adds to the
  ///   freshest (latest-expiry) batch / a new no-expiry batch.
  /// - negative delta: consumes earliest-expiry batches first (no-expiry
  ///   last), or only [batchId] when given. One movement row per batch slice;
  ///   the returned movement is the first slice.
  /// - item.quantity / expiry_date are recomputed from batches afterwards.
  Future<Map<String, Object?>> applyAdjust(
      Tx tx, String itemId, double delta, String kind, String actorId,
      {String? note,
      String? shoppingItemId,
      String? clientOpId,
      String? batchId,
      DateTime? expiryDate}) async {
    final item = await tx.queryOne(
        'SELECT * FROM grocery_items WHERE id=@id FOR UPDATE', {'id': itemId});
    if (item == null) throw ApiException.notFound('grocery item not found');
    if (clientOpId != null) {
      // Offline-sync idempotency: a retried queued op returns the original
      // movement instead of applying the delta twice.
      final existing = await tx.queryOne(
          'SELECT * FROM stock_movements WHERE client_op_id=@op AND grocery_item_id=@i',
          {'op': clientOpId, 'i': itemId});
      if (existing != null) return existing;
    }
    final before = asDouble(item['quantity']) ?? 0;
    if (before + delta < 0) {
      throw ApiException.unprocessable('quantity cannot go below 0');
    }
    if (kind == 'adjust' && (note == null || note.isEmpty)) {
      throw ApiException.unprocessable('adjust requires a note (reason)');
    }
    final amount = delta.abs();
    final slices = <({String batchId, double qty})>[];

    if (delta > 0) {
      Map<String, Object?>? batch;
      if (batchId != null) {
        batch = await tx.queryOne(
            'SELECT * FROM grocery_batches WHERE id=@bid AND grocery_item_id=@i FOR UPDATE',
            {'bid': batchId, 'i': itemId});
        if (batch == null) {
          throw ApiException.unprocessable('batch not found for this item');
        }
        if (expiryDate != null) {
          await tx.execute(
              'UPDATE grocery_batches SET expiry_date=@e WHERE id=@bid',
              {'e': expiryDate, 'bid': batchId});
        }
      } else if (expiryDate != null) {
        batch = await tx.queryOne('''
          INSERT INTO grocery_batches(grocery_item_id, quantity, expiry_date)
          VALUES (@i,0,@e) RETURNING *
        ''', {'i': itemId, 'e': expiryDate});
      } else {
        batch = await tx.queryOne('''
          SELECT * FROM grocery_batches WHERE grocery_item_id=@i
            AND quantity > 0
            AND (expiry_date IS NULL OR expiry_date >= current_date)
          ORDER BY expiry_date DESC NULLS LAST, purchased_at DESC
          LIMIT 1 FOR UPDATE
        ''', {'i': itemId});
        batch ??= await tx.queryOne('''
          INSERT INTO grocery_batches(grocery_item_id, quantity, expiry_date)
          VALUES (@i,0,NULL) RETURNING *
        ''', {'i': itemId});
      }
      final bid = batch!['id'].toString();
      await tx.execute(
          'UPDATE grocery_batches SET quantity=quantity+@q WHERE id=@bid',
          {'q': amount, 'bid': bid});
      slices.add((batchId: bid, qty: amount));
    } else {
      final batches = batchId != null
          ? await tx.query(
              'SELECT * FROM grocery_batches WHERE id=@bid AND grocery_item_id=@i FOR UPDATE',
              {'bid': batchId, 'i': itemId})
          : await tx.query('''
              SELECT * FROM grocery_batches WHERE grocery_item_id=@i AND quantity > 0
              ORDER BY expiry_date ASC NULLS LAST, purchased_at ASC
              FOR UPDATE
            ''', {'i': itemId});
      if (batchId != null && batches.isEmpty) {
        throw ApiException.unprocessable('batch not found for this item');
      }
      var remaining = amount;
      for (final b in batches) {
        if (remaining <= 0) break;
        final avail = asDouble(b['quantity']) ?? 0;
        if (avail <= 0) continue;
        final take = avail < remaining ? avail : remaining;
        final bid = b['id'].toString();
        await tx.execute(
            'UPDATE grocery_batches SET quantity=quantity-@q WHERE id=@bid',
            {'q': take, 'bid': bid});
        slices.add((batchId: bid, qty: take));
        // Stay on the column's 3 decimals so float residue never spills
        // into another batch.
        remaining = ((remaining - take) * 1000).round() / 1000;
      }
      if (remaining > 0.0000001) {
        throw ApiException.unprocessable('quantity cannot go below 0');
      }
    }

    Map<String, Object?>? first;
    for (var i = 0; i < slices.length; i++) {
      final s = slices[i];
      final mv = await tx.queryOne('''
        INSERT INTO stock_movements(grocery_item_id, delta, kind, actor_id, shopping_item_id, client_op_id, batch_id, note)
        VALUES (@i,@d,@k,@a,@s,@op,@bid,@n) RETURNING *
      ''', {
        'i': itemId,
        'd': delta > 0 ? s.qty : -s.qty,
        'k': kind,
        'a': actorId,
        's': shoppingItemId,
        // Only the first slice carries the idempotency key (unique index).
        'op': i == 0 ? clientOpId : null,
        'bid': s.batchId,
        'n': note,
      });
      first ??= mv;
    }

    final sums = await tx.queryOne('''
      SELECT coalesce(sum(quantity),0) AS q,
             min(expiry_date) FILTER (WHERE quantity > 0) AS e
      FROM grocery_batches WHERE grocery_item_id=@i
    ''', {'i': itemId});
    final totalQty = asDouble(sums?['q']) ?? (before + delta);
    final minExpiry = asDate(sums?['e']);
    if (totalQty > 0) {
      await tx.execute(
          'UPDATE grocery_items SET quantity=@q, expiry_date=@e WHERE id=@id',
          {'q': totalQty, 'e': minExpiry, 'id': itemId});
    } else {
      await tx.execute('UPDATE grocery_items SET quantity=@q WHERE id=@id',
          {'q': totalQty, 'id': itemId});
    }
    return first!;
  }

  Future<Response> adjust(Request req, AuthUser user, String id) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final today = await _today(hid);
    await _item(id, hid);
    final raw = optNum(b, 'delta');
    if (raw == null) {
      throw ApiException.unprocessable('delta must be a number');
    }
    final delta = (raw * 1000).round() / 1000;
    if (delta == 0) throw ApiException.unprocessable('delta must be non-zero');
    final kind = reqString(b, 'kind');
    if (!{'restock', 'consume', 'adjust', 'expired', 'purchase'}.contains(kind)) {
      throw ApiException.unprocessable('invalid kind');
    }
    final shoppingItemId = optString(b, 'shopping_item_id');
    late Map<String, Object?> movement;
    late Map<String, Object?> updated;
    await db.transaction<void>((tx) async {
      movement = await applyAdjust(tx, id, delta, kind, user.id,
          note: optString(b, 'note'),
          shoppingItemId: shoppingItemId,
          clientOpId: optString(b, 'client_op_id'),
          batchId: optString(b, 'batch_id'),
          expiryDate: b['expiry_date'] == null
              ? null
              : parseBodyDate(b['expiry_date'], 'expiry_date'));
      updated = (await tx.queryOne(
          'SELECT * FROM grocery_items WHERE id=@id', {'id': id}))!;
    });
    await audit(db, hid, user.id, 'grocery_item', id, 'stock_$kind', {
      'delta': delta,
      'movement_id': movement['id'].toString(),
    });
    return jsonOk({
      'item': await itemJsonFull(updated, today),
      'movement': movementJson(movement),
    });
  }

  // -------------------------------------------------------------------------
  // Shopping lists
  // -------------------------------------------------------------------------

  Map<String, Object?> shoppingItemJson(Map<String, Object?> r) => {
        'id': r['id'].toString(),
        'list_id': r['list_id'].toString(),
        'grocery_item_id': r['grocery_item_id']?.toString(),
        'name': r['name'],
        'quantity_needed': asDouble(r['quantity_needed']),
        'unit': r['unit'],
        'checked': r['checked'] == true,
        'checked_by': r['checked_by']?.toString(),
        'checked_at': asDateTime(r['checked_at'])?.toIso8601String(),
        'added_by': r['added_by'].toString(),
      };

  Future<Map<String, Object?>> _listRow(String id, String hid) async {
    final r = await db.queryOne(
        'SELECT * FROM shopping_lists WHERE id=@id AND household_id=@h',
        {'id': id, 'h': hid});
    if (r == null) throw ApiException.notFound('shopping list not found');
    return r;
  }

  Future<Response> listLists(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final rows = await db.query('''
      SELECT * FROM shopping_lists WHERE household_id=@h
      ORDER BY created_at DESC LIMIT 50
    ''', {'h': hid});
    final out = <Object?>[];
    for (final r in rows) {
      final items = await db.query(
          'SELECT * FROM shopping_items WHERE list_id=@l ORDER BY created_at',
          {'l': r['id'].toString()});
      out.add({
        'id': r['id'].toString(),
        'name': r['name'],
        'status': r['status'],
        'created_at': asDateTime(r['created_at'])?.toIso8601String(),
        'items': items.map(shoppingItemJson).toList(),
      });
    }
    return jsonOk({'items': out});
  }

  Future<Response> createList(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final name = optString(b, 'name') ?? 'Shopping';
    final row = await db.queryOne('''
      INSERT INTO shopping_lists(household_id, name) VALUES (@h,@n) RETURNING *
    ''', {'h': hid, 'n': name});
    return jsonOk({
      'id': row!['id'].toString(),
      'household_id': hid,
      'name': row['name'],
      'status': row['status'],
      'items': <Object?>[],
    }, status: 201);
  }

  Future<Response> getList(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final r = await _listRow(id, hid);
    final items = await db.query(
        'SELECT * FROM shopping_items WHERE list_id=@l ORDER BY created_at', {'l': id});
    return jsonOk({
      'id': r['id'].toString(),
      'name': r['name'],
      'status': r['status'],
      'items': items.map(shoppingItemJson).toList(),
    });
  }

  Future<Response> addItem(Request req, AuthUser user, String listId) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    await _listRow(listId, hid);
    final giId = optString(b, 'grocery_item_id');
    if (giId != null) await _item(giId, hid);
    final row = await db.queryOne('''
      INSERT INTO shopping_items(list_id, grocery_item_id, name, quantity_needed, unit, added_by)
      VALUES (@l,@g,@n,@q,@u,@by) RETURNING *
    ''', {
      'l': listId, 'g': giId, 'n': reqString(b, 'name'),
      'q': optNum(b, 'quantity_needed'),
      'u': optString(b, 'unit'), 'by': user.id,
    });
    return jsonOk(shoppingItemJson(row!), status: 201);
  }

  Future<Response> patchItem(
      Request req, AuthUser user, String listId, String itemId) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    await _listRow(listId, hid);
    final cur = await db.queryOne(
        'SELECT * FROM shopping_items WHERE id=@id AND list_id=@l',
        {'id': itemId, 'l': listId});
    if (cur == null) throw ApiException.notFound('shopping item not found');
    final sets = <String>[];
    final params = <String, Object?>{'id': itemId};
    if (b.containsKey('checked')) {
      final checked = optBool(b, 'checked', false);
      sets.add('checked=@checked');
      params['checked'] = checked;
      sets.add('checked_by=@by');
      params['by'] = checked ? user.id : null;
      sets.add('checked_at=${checked ? 'now()' : 'NULL'}');
    }
    if (b.containsKey('name')) {
      sets.add('name=@name');
      params['name'] = reqString(b, 'name');
    }
    if (b.containsKey('quantity_needed')) {
      sets.add('quantity_needed=@q');
      params['q'] = optNum(b, 'quantity_needed');
    }
    if (sets.isEmpty) throw ApiException.badRequest('no fields to update');
    final rows = await db.query(
        'UPDATE shopping_items SET ${sets.join(', ')} WHERE id=@id RETURNING *',
        params);
    return jsonOk(shoppingItemJson(rows.first));
  }

  /// Checks an item off and restocks the linked grocery item in one tx.
  Future<Response> restockItem(
      Request req, AuthUser user, String listId, String itemId) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    await _listRow(listId, hid);
    final cur = await db.queryOne(
        'SELECT * FROM shopping_items WHERE id=@id AND list_id=@l',
        {'id': itemId, 'l': listId});
    if (cur == null) throw ApiException.notFound('shopping item not found');
    final giId = cur['grocery_item_id']?.toString();
    if (giId == null) {
      throw ApiException.unprocessable('shopping item is not linked to a grocery item; use PATCH checked');
    }
    final qty = optNum(b, 'quantity') ??
        asDouble(cur['quantity_needed']) ??
        1;
    if (qty <= 0) throw ApiException.unprocessable('quantity must be > 0');
    late Map<String, Object?> movement;
    await _item(giId, hid);
    await db.transaction<void>((tx) async {
      // Claim the item first: a double tap or retry must not add stock twice.
      final claimed = await tx.query(
          'UPDATE shopping_items SET checked=true, checked_by=@by, checked_at=now() WHERE id=@id AND NOT checked RETURNING id',
          {'by': user.id, 'id': itemId});
      if (claimed.isEmpty) {
        throw ApiException.conflict('item is already checked off');
      }
      movement = await applyAdjust(tx, giId, qty, 'purchase', user.id,
          note: 'restocked from shopping list',
          shoppingItemId: itemId,
          expiryDate: b['expiry_date'] == null
              ? null
              : parseBodyDate(b['expiry_date'], 'expiry_date'));
    });
    return jsonOk({'movement': movementJson(movement), 'restocked': true});
  }

  Future<Response> fromLowStock(Request req, AuthUser user) async {
    final b = req.contentLength == 0
        ? <String, Object?>{}
        : await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final low = await db.query('''
      SELECT * FROM grocery_items
      WHERE household_id=@h AND archived_at IS NULL
        AND low_stock_threshold IS NOT NULL AND quantity < low_stock_threshold
      ORDER BY name
    ''', {'h': hid});
    if (low.isEmpty) {
      // Nothing to add — don't create an empty list that would then block
      // today's generation with a 409 when something does run low.
      throw ApiException.unprocessable(
          'No low-stock items right now — nothing was added');
    }
    // Add to the list already in use, so earlier items never drop out of
    // view; only items not yet on it are added.
    var created = <Object?>[];
    late String listId;
    late String listName;
    await db.transaction<void>((tx) async {
      var list = await tx.queryOne('''
        SELECT * FROM shopping_lists WHERE household_id=@h AND status='open'
        ORDER BY created_at DESC LIMIT 1 FOR UPDATE
      ''', {'h': hid});
      list ??= await tx.queryOne('''
        INSERT INTO shopping_lists(household_id, name) VALUES (@h,'Shopping') RETURNING *
      ''', {'h': hid});
      listId = list!['id'].toString();
      listName = list['name'].toString();
      final present = await tx.query(
          'SELECT grocery_item_id FROM shopping_items WHERE list_id=@l AND NOT checked AND grocery_item_id IS NOT NULL',
          {'l': listId});
      final onList = {for (final r in present) r['grocery_item_id'].toString()};
      var added = 0;
      for (final it in low) {
        if (onList.contains(it['id'].toString())) continue;
        final needed = (asDouble(it['low_stock_threshold']) ?? 0) -
            (asDouble(it['quantity']) ?? 0);
        await tx.queryOne('''
          INSERT INTO shopping_items(list_id, grocery_item_id, name, quantity_needed, unit, added_by)
          VALUES (@l,@g,@n,@q,@u,@by) RETURNING id
        ''', {
          'l': listId, 'g': it['id'].toString(), 'n': it['name'],
          'q': needed > 0 ? needed : null, 'u': it['unit'], 'by': user.id,
        });
        added++;
      }
      if (added == 0) {
        throw ApiException.conflict('Low-stock items are already on the list');
      }
      final all = await tx.query(
          'SELECT * FROM shopping_items WHERE list_id=@l ORDER BY created_at',
          {'l': listId});
      created = all.map(shoppingItemJson).toList();
    });
    return jsonOk(
        {'id': listId, 'name': listName, 'status': 'open', 'items': created},
        status: 201);
  }

  Future<Response> completeList(
      Request req, AuthUser user, String listId) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    await _listRow(listId, hid);
    await db.query(
        "UPDATE shopping_lists SET status='done' WHERE id=@id", {'id': listId});
    return jsonOk({'id': listId, 'status': 'done'});
  }

  Future<Response> exportCsv(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final rows = await db.query('''
      SELECT name, location, unit, quantity, low_stock_threshold, expiry_date
      FROM grocery_items WHERE household_id=@h AND archived_at IS NULL
      ORDER BY location, name
    ''', {'h': hid});
    String esc(Object? v) {
      final s = '${v ?? ''}';
      return s.contains(',') || s.contains('"')
          ? '"${s.replaceAll('"', '""')}"'
          : s;
    }

    final buf = StringBuffer(
        'name,location,unit,quantity,low_stock_threshold,expiry_date\n');
    for (final r in rows) {
      buf.writeln([
        esc(r['name']), esc(r['location']), esc(r['unit']),
        asDouble(r['quantity']) ?? '', asDouble(r['low_stock_threshold']) ?? '',
        isoDate(asDate(r['expiry_date'])),
      ].join(','));
    }
    return Response(200, headers: {
      'content-type': 'text/csv; charset=utf-8',
      'content-disposition': 'attachment; filename="grocery.csv"',
    }, body: buf.toString());
  }
}
