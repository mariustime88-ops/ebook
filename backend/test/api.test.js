import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import jwt from 'jsonwebtoken';
import { createApp } from '../src/http/routes.js';
import { signAccessToken } from '../src/http/auth.js';

const jwtSecret = 'test-secret-with-more-than-thirty-two-characters';

test('access tokens remain valid for 30 days', () => {
  const payload = jwt.decode(signAccessToken(1, jwtSecret));

  assert.equal(payload.exp - payload.iat, 30 * 24 * 60 * 60);
});

async function startServer(t, pool, options = {}) {
  const privateFilesDirectory = await mkdtemp(
    path.join(os.tmpdir(), 'application-livre-api-'),
  );
  const server = createApp({
    pool,
    jwtSecret,
    corsOrigins: [
      'http://localhost:5013',
      'http://127.0.0.1:5013',
      'http://localhost:5014',
      'http://127.0.0.1:5014',
    ],
    privateFilesDirectory,
    ...options,
  }).listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(async () => {
    server.closeAllConnections();
    await new Promise((resolve, reject) => {
      server.close((error) => (error ? reject(error) : resolve()));
    });
    await rm(privateFilesDirectory, { recursive: true, force: true });
  });

  const address = server.address();
  return {
    baseUrl: `http://127.0.0.1:${address.port}/api`,
    privateFilesDirectory,
  };
}

test('allows registration requests from the local Flutter web port 5014', async (t) => {
  const app = await startServer(t, {
    execute: async () => {
      throw new Error('Un précontrôle CORS ne doit pas interroger MySQL.');
    },
  });

  const response = await fetch(`${app.baseUrl}/auth/register`, {
    method: 'OPTIONS',
    headers: {
      Origin: 'http://127.0.0.1:5014',
      'Access-Control-Request-Method': 'POST',
      'Access-Control-Request-Headers': 'content-type',
    },
  });

  assert.equal(response.status, 204);
  assert.equal(
    response.headers.get('access-control-allow-origin'),
    'http://127.0.0.1:5014',
  );
});

test('health endpoint responds without querying the database', async (t) => {
  const app = await startServer(t, {
    execute: async () => {
      throw new Error('La vérification de disponibilité ne doit pas interroger MySQL.');
    },
  });

  const response = await fetch(`${app.baseUrl}/health/live`);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { status: 'ok' });
});

test('payment return redirects to the app with a validated order ID', async (t) => {
  const app = await startServer(t, {
    execute: async () => {
      throw new Error('Un retour de paiement ne doit pas interroger MySQL.');
    },
  });

  const response = await fetch(
    `${app.baseUrl}/payments/return?orderId=19`,
    { redirect: 'manual' },
  );
  assert.equal(response.status, 303);
  assert.equal(
    response.headers.get('location'),
    'ebookpro://payment-return?orderId=19',
  );

  const invalidResponse = await fetch(
    `${app.baseUrl}/payments/return?orderId=invalid`,
    { redirect: 'manual' },
  );
  assert.equal(invalidResponse.status, 400);
});

test('author-only routes reject unauthenticated requests', async (t) => {
  const app = await startServer(t, {
    execute: async () => {
      throw new Error('Une requête non authentifiée ne doit pas accéder à MySQL.');
    },
  });

  const response = await fetch(`${app.baseUrl}/author/books`);
  assert.equal(response.status, 401);
  assert.equal((await response.json()).error, 'AUTHENTICATION_REQUIRED');
});

test('legacy payment destination routes are removed', async (t) => {
  const app = await startServer(t, {
    execute: async () => {
      throw new Error('Removed payment routes must not access the database.');
    },
  });

  for (const route of ['/author/payout-destination', '/admin/settings/payment-destination']) {
    const response = await fetch(`${app.baseUrl}${route}`);
    assert.equal(response.status, 404);
  }
});

test('administration routes reject readers even with a valid token', async (t) => {
  const app = await startServer(t, {
    execute: async (sql) => {
      assert.match(sql, /FROM platform_users WHERE id = \? LIMIT 1/);
      return [[{
        id: 8,
        email: 'reader@example.test',
        display_name: 'Lecteur',
        role: 'reader',
        status: 'active',
      }], []];
    },
  });
  const token = signAccessToken(8, jwtSecret);

  const response = await fetch(`${app.baseUrl}/admin/users`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  assert.equal(response.status, 403);
  assert.equal((await response.json()).error, 'FORBIDDEN');
});

test('book listing only returns approved catalogue entries', async (t) => {
  const app = await startServer(t, {
    execute: async (sql) => {
      assert.match(sql, /b\.status = 'approved'/);
      if (/SELECT COUNT\(\*\)/.test(sql)) {
        return [[{ total: 1 }], []];
      }
      assert.match(sql, /LIMIT 10 OFFSET 20/);
      assert.doesNotMatch(sql, /LIMIT\s+\?/);
      return [[{
        id: 4,
        title: 'Un livre validé',
        description: 'Un extrait de démonstration.',
        price_amount: '5.00',
        currency: 'XOF',
        file_type: 'pdf',
        author_name: 'Auteur',
      }], []];
    },
  });

  const response = await fetch(`${app.baseUrl}/books?page=3&limit=10`);
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.total, 1);
  assert.equal(result.page, 3);
  assert.equal(result.limit, 10);
  assert.equal(result.books[0].title, 'Un livre validé');
});

test('public categories only include active catalogue categories', async (t) => {
  const app = await startServer(t, {
    execute: async (sql) => {
      assert.match(sql, /FROM platform_categories/);
      assert.match(sql, /WHERE is_active = 1/);
      return [[{ id: 2, name: 'Jeunesse' }], []];
    },
  });

  const response = await fetch(`${app.baseUrl}/categories`);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    categories: [{ id: 2, name: 'Jeunesse' }],
  });
});

test('book listing applies category, format, price and bestseller filters', async (t) => {
  const calls = [];
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      calls.push({ sql, parameters });
      if (/SELECT COUNT\(\*\)/.test(sql)) return [[{ total: 1 }], []];
      return [[{
        id: 4,
        title: 'Un livre filtré',
        category_id: 2,
        category_name: 'Jeunesse',
        sales_count: 3,
      }], []];
    },
  });

  const response = await fetch(
    `${app.baseUrl}/books?categoryId=2&fileType=pdf&minPrice=100&maxPrice=500&sort=best_sellers`,
  );
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.books[0].category_name, 'Jeunesse');
  assert.equal(calls.length, 2);
  for (const call of calls) {
    assert.match(call.sql, /b\.category_id = \?/);
    assert.match(call.sql, /b\.file_type = \?/);
    assert.match(call.sql, /b\.price_amount >= \?/);
    assert.match(call.sql, /b\.price_amount <= \?/);
    assert.ok(call.parameters.includes(2));
    assert.ok(call.parameters.includes('pdf'));
    assert.ok(call.parameters.includes(100));
    assert.ok(call.parameters.includes(500));
  }
  assert.match(calls[0].sql, /sales\.sales_count DESC, b\.created_at DESC/);
});

test('readers can add and remove approved books from favorites', async (t) => {
  const writes = [];
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
        return [[{
          id: 9,
          email: 'reader@example.test',
          display_name: 'Lecteur',
          role: 'reader',
          status: 'active',
        }], []];
      }
      if (sql.includes('FROM platform_book_favorites f')) {
        return [[{ id: 4, title: 'Livre favori' }], []];
      }
      if (sql.includes("FROM platform_books\n         WHERE id = ? AND status = 'approved'")) {
        return [[{ id: 4 }], []];
      }
      if (sql.includes('INSERT INTO platform_book_favorites')) {
        writes.push({ sql, parameters });
        return [{ affectedRows: 1 }, []];
      }
      if (sql.includes('DELETE FROM platform_book_favorites')) {
        writes.push({ sql, parameters });
        return [{ affectedRows: 1 }, []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
  });
  const token = signAccessToken(9, jwtSecret);
  const headers = { Authorization: `Bearer ${token}` };

  const listed = await fetch(`${app.baseUrl}/favorites`, { headers });
  assert.equal(listed.status, 200);
  assert.equal((await listed.json()).books[0].title, 'Livre favori');

  const added = await fetch(`${app.baseUrl}/favorites/4`, {
    method: 'POST',
    headers: { ...headers, 'Content-Type': 'application/json' },
    body: '{}',
  });
  assert.equal(added.status, 200);
  assert.deepEqual(await added.json(), { isFavorite: true });

  const removed = await fetch(`${app.baseUrl}/favorites/4`, {
    method: 'DELETE',
    headers,
  });
  assert.equal(removed.status, 200);
  assert.deepEqual(await removed.json(), { isFavorite: false });
  assert.equal(writes.length, 2);
});

test('book reviews require a confirmed purchase and notify the author', async (t) => {
  let hasPurchase = false;
  const writes = [];
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
        return [[{
          id: 9,
          email: 'reader@example.test',
          display_name: 'Lecteur',
          role: 'reader',
          status: 'active',
        }], []];
      }
      if (sql.includes('FROM platform_books WHERE id = ? AND status')) {
        return [[{ id: 4, title: 'Livre aimé', author_id: 2 }], []];
      }
      if (sql.includes('FROM platform_orders') && sql.includes("status = 'paid'")) {
        return [hasPurchase ? [{ id: 19 }] : [], []];
      }
      if (sql.includes('INSERT INTO platform_book_reviews')) {
        writes.push({ table: 'review', parameters });
        return [{ affectedRows: 1 }, []];
      }
      if (sql.includes('INSERT INTO platform_notifications')) {
        writes.push({ table: 'notification', parameters });
        return [{ affectedRows: 1 }, []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
  });
  const token = signAccessToken(9, jwtSecret);
  const options = {
    method: 'PUT',
    headers: {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ rating: 5, reviewText: 'Très bon livre.' }),
  };

  const rejected = await fetch(`${app.baseUrl}/books/4/reviews`, options);
  assert.equal(rejected.status, 403);
  assert.equal((await rejected.json()).error, 'PURCHASE_REQUIRED');

  hasPurchase = true;
  const accepted = await fetch(`${app.baseUrl}/books/4/reviews`, options);
  assert.equal(accepted.status, 200);
  assert.equal((await accepted.json()).review.rating, 5);
  assert.deepEqual(writes.map((write) => write.table), ['review', 'notification']);
});

test('reader progress is private and can only be saved for purchased books', async (t) => {
  let hasPurchase = false;
  let savedProgress;
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
        return [[{
          id: 9,
          email: 'reader@example.test',
          display_name: 'Lecteur',
          role: 'reader',
          status: 'active',
        }], []];
      }
      if (sql.includes('FROM platform_orders') && sql.includes("status = 'paid'")) {
        return [hasPurchase ? [{ id: 19 }] : [], []];
      }
      if (sql.includes('FROM platform_reader_progress')) {
        return [[{ pdf_page: 8, docx_offset: '320.500', docx_paragraph: 12 }], []];
      }
      if (sql.includes('INSERT INTO platform_reader_progress')) {
        savedProgress = parameters;
        return [{ affectedRows: 1 }, []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
  });
  const token = signAccessToken(9, jwtSecret);
  const headers = {
    Authorization: `Bearer ${token}`,
    'Content-Type': 'application/json',
  };

  const forbidden = await fetch(`${app.baseUrl}/reader/progress/4`, {
    method: 'PUT',
    headers,
    body: JSON.stringify({ pdfPage: 8, docxOffset: 320.5, docxParagraph: 12 }),
  });
  assert.equal(forbidden.status, 403);

  hasPurchase = true;
  const saved = await fetch(`${app.baseUrl}/reader/progress/4`, {
    method: 'PUT',
    headers,
    body: JSON.stringify({ pdfPage: 8, docxOffset: 320.5, docxParagraph: 12 }),
  });
  assert.equal(saved.status, 200);
  assert.deepEqual(savedProgress, [9, 4, 8, 320.5, 12]);

  const loaded = await fetch(`${app.baseUrl}/reader/progress/4`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  assert.equal(loaded.status, 200);
  assert.equal((await loaded.json()).progress.pdf_page, 8);
});

test('notification endpoints only return and update the signed-in user’s records', async (t) => {
  const updates = [];
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
        return [[{
          id: 9,
          email: 'reader@example.test',
          display_name: 'Lecteur',
          role: 'reader',
          status: 'active',
        }], []];
      }
      if (sql.includes('SELECT id, notification_type')) {
        assert.deepEqual(parameters, [9]);
        return [[{ id: 1, title: 'Achat confirmé' }], []];
      }
      if (sql.includes('SELECT COUNT(*) AS unread_count')) {
        return [[{ unread_count: 1 }], []];
      }
      if (sql.includes('UPDATE platform_notifications SET read_at')) {
        updates.push(parameters);
        return [{ affectedRows: 1 }, []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
  });
  const token = signAccessToken(9, jwtSecret);
  const headers = { Authorization: `Bearer ${token}` };

  const listed = await fetch(`${app.baseUrl}/notifications`, { headers });
  assert.equal(listed.status, 200);
  assert.equal((await listed.json()).unreadCount, 1);

  const marked = await fetch(`${app.baseUrl}/notifications/read-all`, {
    method: 'PATCH',
    headers,
  });
  assert.equal(marked.status, 200);
  assert.deepEqual(updates, [[9]]);
});

test('book listing rejects an inverted price range before querying MySQL', async (t) => {
  const app = await startServer(t, {
    execute: async () => {
      throw new Error('Une plage de prix invalide ne doit pas interroger MySQL.');
    },
  });

  const response = await fetch(
    `${app.baseUrl}/books?minPrice=500&maxPrice=100`,
  );
  assert.equal(response.status, 400);
});

test('administrator can create and deactivate a book category', async (t) => {
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
        return [[{
          id: 2,
          email: 'admin@example.test',
          display_name: 'Administrateur',
          role: 'admin',
          status: 'active',
        }], []];
      }
      if (sql.includes('INSERT INTO platform_categories')) {
        assert.deepEqual(parameters, [
          'Éducation et manuels',
          'education-et-manuels',
        ]);
        return [{ insertId: 12, affectedRows: 1 }, []];
      }
      if (sql.includes('UPDATE platform_categories')) {
        assert.deepEqual(parameters, [0, 12]);
        return [{ affectedRows: 1 }, []];
      }
      if (sql.includes('SELECT id, name, slug, is_active')) {
        return [[{
          id: 12,
          name: 'Éducation et manuels',
          slug: 'education-et-manuels',
          is_active: 0,
        }], []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
  });
  const token = signAccessToken(2, jwtSecret);

  const created = await fetch(`${app.baseUrl}/admin/categories`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ name: 'Éducation et manuels' }),
  });
  assert.equal(created.status, 201);
  assert.equal((await created.json()).category.id, 12);

  const updated = await fetch(`${app.baseUrl}/admin/categories/12`, {
    method: 'PATCH',
    headers: {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ isActive: false }),
  });
  assert.equal(updated.status, 200);
  assert.equal((await updated.json()).category.is_active, 0);
});

  test('checkout reports a clear error while SasPay is not configured', async (t) => {
    const app = await startServer(t, {
      execute: async (sql) => {
        if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
          return [[{
            id: 9,
            email: 'reader@example.test',
            display_name: 'Lecteur test',
            role: 'reader',
            status: 'active',
          }], []];
        }
        if (sql.includes('FROM platform_orders')) return [[], []];
        throw new Error(`Requête non prévue dans le test : ${sql}`);
      },
    });
    const token = signAccessToken(9, jwtSecret);

    const response = await fetch(`${app.baseUrl}/payments/checkout`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ bookId: 4 }),
    });

    assert.equal(response.status, 503);
    assert.equal((await response.json()).error, 'PAYMENT_NOT_CONFIGURED');
  });

  test('checkout confirms a paid pending SasPay session instead of reopening it', async (t) => {
    const updates = [];
    const app = await startServer(t, {
      execute: async (sql, parameters) => {
        if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
          return [[{
            id: 9,
            email: 'reader@example.test',
            display_name: 'Lecteur test',
            role: 'reader',
            status: 'active',
          }], []];
        }
        if (sql.includes('FROM platform_orders')) {
          return [[{
            id: 19,
            status: 'pending_payment',
            provider_reference: 'session-19',
            amount: '1000.00',
            currency: 'XOF',
            payment_provider: 'SasPay',
          }], []];
        }
        if (sql.includes("SET status = 'paid'")) {
          updates.push(parameters);
          return [{ affectedRows: 1 }, []];
        }
        if (sql.includes('FROM platform_books WHERE id = ? LIMIT 1')) {
          return [[{ id: 4, title: 'Livre acheté', author_id: 2 }], []];
        }
        if (sql.includes('INSERT INTO platform_notifications')) {
          return [{ affectedRows: 1 }, []];
        }
        throw new Error(`Requête non prévue dans le test : ${sql}`);
      },
    }, {
      saspay: {
        getCheckoutStatus: async () => ({
          status: 'PAID',
          transaction_id: 'payment-19',
        }),
        verifyPayment: async () => ({
          id: 'payment-19',
          status: 'SUCCESS',
          requested_amount: '1000.00',
          currency: 'XOF',
          flow_direction: 'INBOUND',
        }),
        getCheckoutSession: async () => {
          throw new Error('Une transaction approuvée ne doit pas être rouverte.');
        },
      },
    });
    const token = signAccessToken(9, jwtSecret);

    const response = await fetch(`${app.baseUrl}/payments/checkout`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ bookId: 4 }),
    });

    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), {
      orderId: 19,
      alreadyPaid: true,
    });
    assert.deepEqual(updates, [[19, 9]]);
  });

  test('checkout reopens an unpaid SasPay session without creating a duplicate', async (t) => {
    let openedSessionId;
    const app = await startServer(t, {
      execute: async (sql) => {
        if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
          return [[{
            id: 9,
            email: 'reader@example.test',
            display_name: 'Lecteur test',
            role: 'reader',
            status: 'active',
          }], []];
        }
        if (sql.includes('FROM platform_orders')) {
          return [[{
            id: 19,
            status: 'pending_payment',
            provider_reference: 'session-19',
            amount: '1000.00',
            currency: 'XOF',
            payment_provider: 'SasPay',
          }], []];
        }
        throw new Error(`Aucune écriture ne doit être effectuée : ${sql}`);
      },
    }, {
      saspay: {
        getCheckoutStatus: async () => ({ status: 'PENDING' }),
        getCheckoutSession: async (sessionId) => {
          openedSessionId = sessionId;
          return {
            checkout_url: 'https://sandbox-checkout.saspay.me/checkout/test',
          };
        },
      },
    });
    const token = signAccessToken(9, jwtSecret);

    const response = await fetch(`${app.baseUrl}/payments/checkout`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ bookId: 4 }),
    });

    assert.equal(response.status, 200);
    assert.equal(openedSessionId, 'session-19');
    assert.equal(
      (await response.json()).paymentUrl,
      'https://sandbox-checkout.saspay.me/checkout/test',
    );
  });

  test('checkout works without author payout details and stores the commission split', async (t) => {
    let insertedOrder;
    let checkoutInput;
    const app = await startServer(t, {
      execute: async (sql, parameters) => {
        if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
          return [[{
            id: 9,
            email: 'reader@example.test',
            display_name: 'Lecteur test',
            role: 'reader',
            status: 'active',
          }], []];
        }
        if (sql.includes('FROM platform_orders')) {
          return [[], []];
        }
        if (sql.includes("b.status = 'approved'")) {
          return [[{
            id: 4,
            title: 'Livre validé',
            price_amount: '1000.00',
            currency: 'XOF',
            author_id: 7,
            author_name: 'Auteur test',
          }], []];
        }
        if (sql.includes("setting_key = 'commission_percent'")) {
          return [[{ setting_value: '20.00' }], []];
        }
        if (sql.includes('INSERT INTO platform_orders')) {
          insertedOrder = parameters;
          return [{ insertId: 19 }, []];
        }
        if (sql.includes('SET provider_reference = ?')) {
          assert.deepEqual(parameters, ['session-19', 19]);
          return [{ affectedRows: 1 }, []];
        }
        throw new Error(`Requête non prévue dans le test : ${sql}`);
      },
    }, {
      saspay: {
        createCheckout: async (input) => {
          checkoutInput = input;
          return {
            sessionId: 'session-19',
            paymentUrl: 'https://sandbox-checkout.saspay.me/checkout/test',
          };
        },
      },
      saspayEnvironment: 'sandbox',
      publicApiUrl: 'https://api.example.test',
    });
    const token = signAccessToken(9, jwtSecret);

    const response = await fetch(`${app.baseUrl}/payments/checkout`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ bookId: 4 }),
    });

    assert.equal(response.status, 201);
    assert.deepEqual(await response.json(), {
      orderId: 19,
      alreadyPaid: false,
      paymentUrl: 'https://sandbox-checkout.saspay.me/checkout/test',
      amount: 1000,
      currency: 'XOF',
      environment: 'sandbox',
    });
    assert.deepEqual(insertedOrder, [9, 4, 1000, 200, 800, '20.00']);
    assert.equal(checkoutInput.orderId, 19);
    assert.equal(checkoutInput.currency, 'XOF');
    assert.equal(
      checkoutInput.returnUrl,
      'https://api.example.test/api/payments/return?orderId=19',
    );
    assert.equal(checkoutInput.customer.email, 'reader@example.test');
  });

  test('checkout defaults to a zero commission when no rate is configured', async (t) => {
    let insertedOrder;
    const app = await startServer(t, {
      execute: async (sql, parameters) => {
        if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
          return [[{
            id: 9,
            email: 'reader@example.test',
            display_name: 'Lecteur test',
            role: 'reader',
            status: 'active',
          }], []];
        }
        if (sql.includes('FROM platform_orders')) {
          return [[], []];
        }
        if (sql.includes("b.status = 'approved'")) {
          return [[{
            id: 4,
            title: 'Livre validé',
            price_amount: '1000.00',
            currency: 'XOF',
            author_id: 7,
            author_name: 'Auteur test',
          }], []];
        }
        if (sql.includes("setting_key = 'commission_percent'")) return [[], []];
        if (sql.includes('INSERT INTO platform_orders')) {
          insertedOrder = parameters;
          return [{ insertId: 20 }, []];
        }
        if (sql.includes('SET provider_reference = ?')) {
          return [{ affectedRows: 1 }, []];
        }
        throw new Error(`Requête non prévue dans le test : ${sql}`);
      },
    }, {
      saspay: {
        createCheckout: async () => ({
          sessionId: 'session-20',
          paymentUrl: 'https://sandbox-checkout.saspay.me/checkout/test',
        }),
      },
      saspayEnvironment: 'sandbox',
    });
    const token = signAccessToken(9, jwtSecret);

    const response = await fetch(`${app.baseUrl}/payments/checkout`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ bookId: 4 }),
    });

    assert.equal(response.status, 201);
    assert.deepEqual(insertedOrder, [9, 4, 1000, 0, 1000, '0.00']);
  });

  test('payment verification only marks a matching SasPay transaction paid', async (t) => {
    const updates = [];
    const app = await startServer(t, {
      execute: async (sql, parameters) => {
        if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
          return [[{
            id: 9,
            email: 'reader@example.test',
            display_name: 'Lecteur test',
            role: 'reader',
            status: 'active',
          }], []];
        }
        if (sql.includes('FROM platform_orders WHERE id = ? AND buyer_id = ? LIMIT 1')) {
          return [[{
            id: 19,
            book_id: 4,
            amount: '1000.00',
            currency: 'XOF',
            status: 'pending_payment',
            provider_reference: 'session-19',
          }], []];
        }
        if (sql.includes("SET status = 'paid'")) {
          updates.push(parameters);
          return [{ affectedRows: 1 }, []];
        }
        if (sql.includes('SELECT id, book_id, status FROM platform_orders')) {
          return [[{ id: 19, book_id: 4, status: 'paid' }], []];
        }
        if (sql.includes('FROM platform_books WHERE id = ? LIMIT 1')) {
          return [[{ id: 4, title: 'Livre acheté', author_id: 2 }], []];
        }
        if (sql.includes('INSERT INTO platform_notifications')) {
          return [{ affectedRows: 1 }, []];
        }
        throw new Error(`Requête non prévue dans le test : ${sql}`);
      },
    }, {
      saspay: {
        getCheckoutStatus: async () => ({
          status: 'PAID',
          transaction_id: 'payment-19',
        }),
        verifyPayment: async () => ({
          id: 'payment-19',
          status: 'SUCCESS',
          requested_amount: '1000.00',
          currency: 'XOF',
          flow_direction: 'INBOUND',
        }),
      },
    });
    const token = signAccessToken(9, jwtSecret);

    const response = await fetch(`${app.baseUrl}/payments/orders/19`, {
      headers: { Authorization: `Bearer ${token}` },
    });

    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), {
      orderId: 19,
      bookId: 4,
      paid: true,
    });
    assert.deepEqual(updates, [[19, 9]]);
  });

  test('payment verification rejects an incorrect SasPay amount, currency or direction', async (t) => {
    let payment;
    const app = await startServer(t, {
      execute: async (sql) => {
        if (sql.includes('FROM platform_users WHERE id = ? LIMIT 1')) {
          return [[{
            id: 9,
            email: 'reader@example.test',
            display_name: 'Lecteur test',
            role: 'reader',
            status: 'active',
          }], []];
        }
        if (sql.includes('FROM platform_orders WHERE id = ? AND buyer_id = ? LIMIT 1')) {
          return [[{
            id: 19,
            book_id: 4,
            amount: '1000.00',
            currency: 'XOF',
            status: 'pending_payment',
            provider_reference: 'session-19',
          }], []];
        }
        throw new Error(`Aucune écriture ne doit être effectuée : ${sql}`);
      },
    }, {
      saspay: {
        getCheckoutStatus: async () => ({
          status: 'PAID',
          transaction_id: 'payment-19',
        }),
        verifyPayment: async () => ({
          id: 'payment-19',
          status: 'SUCCESS',
          requested_amount: '1000.00',
          flow_direction: 'INBOUND',
          ...payment,
        }),
      },
    });
    const token = signAccessToken(9, jwtSecret);

    for (const mismatchedPayment of [
      { currency: undefined },
      { currency: 'EUR' },
      { requested_amount: '1001.00', currency: 'XOF' },
      { currency: 'XOF', flow_direction: 'OUTBOUND' },
    ]) {
      payment = mismatchedPayment;
      const response = await fetch(`${app.baseUrl}/payments/orders/19`, {
        headers: { Authorization: `Bearer ${token}` },
      });

      assert.equal(response.status, 200);
      assert.equal((await response.json()).paid, false);
    }
  });

test('registration accepts an eight-character password', async (t) => {
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      assert.match(sql, /INSERT INTO platform_users/);
      assert.equal(parameters[1].startsWith('$2'), true);
      return [{ insertId: 12, affectedRows: 1 }, []];
    },
  });

  const response = await fetch(`${app.baseUrl}/auth/register`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      email: 'lecteur@example.test',
      displayName: 'Lecteur test',
      password: 'abC12345',
      accountType: 'reader',
    }),
  });

  assert.equal(response.status, 201);
  assert.equal((await response.json()).user.status, 'active');
});

test('registration rejects a seven-character password', async (t) => {
  const app = await startServer(t, {
    execute: async () => {
      throw new Error('Un mot de passe invalide ne doit pas être enregistré.');
    },
  });

  const response = await fetch(`${app.baseUrl}/auth/register`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      email: 'lecteur@example.test',
      displayName: 'Lecteur test',
      password: 'abC1234',
      accountType: 'reader',
    }),
  });

  assert.equal(response.status, 400);
  assert.equal((await response.json()).error, 'VALIDATION_ERROR');
});

test('author upload publishes the PDF and stores it in persistent database chunks', async (t) => {
  let insertedBook;
  const insertedChunks = [];
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      if (sql.includes('FROM platform_users WHERE id = ?')) {
        return [[{
          id: 9,
          email: 'author@example.test',
          display_name: 'Auteur',
          role: 'author',
          status: 'active',
        }], []];
      }
      if (sql.includes('FROM platform_categories')) {
        return [[{ id: 1, name: 'Romans et nouvelles' }], []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
    getConnection: async () => ({
      beginTransaction: async () => {},
      execute: async (sql, parameters) => {
        if (sql.includes('INSERT INTO platform_books')) {
          insertedBook = parameters;
          return [{ insertId: 42, affectedRows: 1 }, []];
        }
        if (sql.includes('INSERT INTO platform_book_file_chunks')) {
          insertedChunks.push(parameters);
          return [{ affectedRows: 1 }, []];
        }
        throw new Error(`Requête non prévue dans le test : ${sql}`);
      },
      commit: async () => {},
      rollback: async () => {},
      release: () => {},
    }),
  });

  const token = signAccessToken(9, jwtSecret);
  const form = new FormData();
  form.set('title', 'Livre publié');
  form.set('description', 'Une description suffisamment longue.');
  form.set('categoryId', '1');
  form.set('price', '8');
  form.set('currency', 'XOF');
  form.set(
    'file',
    new Blob([Buffer.from('%PDF-1.7\nExtrait de test')], {
      type: 'application/pdf',
    }),
    'livre.pdf',
  );

  const response = await fetch(`${app.baseUrl}/author/books`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}` },
    body: form,
  });
  assert.equal(response.status, 201);
  const result = await response.json();
  assert.equal(result.book.status, 'approved');
  assert.equal(result.message, 'Votre livre est maintenant publié dans le catalogue.');
  assert.equal(insertedBook[1], 1);
  assert.equal(insertedBook[7], 'livre.pdf');
  assert.equal(insertedBook[8], 'pdf');
  assert.equal(insertedChunks.length, 1);
  assert.equal(insertedChunks[0][1], 'document');
  assert.equal(insertedChunks[0][3].toString(), '%PDF-1.7\nExtrait de test');
});

test('upload rejects a renamed non-document without inserting a book', async (t) => {
  let insertedBook = false;
  const app = await startServer(t, {
    execute: async (sql) => {
      if (sql.includes('FROM platform_users WHERE id = ?')) {
        return [[{
          id: 9,
          email: 'author@example.test',
          display_name: 'Auteur',
          role: 'author',
          status: 'active',
        }], []];
      }
      insertedBook = true;
      throw new Error('Un fichier invalide ne doit pas créer un livre.');
    },
  });

  const token = signAccessToken(9, jwtSecret);
  const form = new FormData();
  form.set('title', 'Faux document');
  form.set('description', 'Une description suffisamment longue.');
  form.set('price', '8');
  form.set('currency', 'XOF');
  form.set(
    'file',
    new Blob(['ceci n’est pas un PDF'], { type: 'application/pdf' }),
    'faux.pdf',
  );

  const response = await fetch(`${app.baseUrl}/author/books`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}` },
    body: form,
  });
  assert.equal(response.status, 400);
  assert.equal((await response.json()).error, 'UNSUPPORTED_FILE');
  assert.equal(insertedBook, false);
});

test('an administrator can download a published book to print it', async (t) => {
  const app = await startServer(t, {
    execute: async (sql) => {
      if (sql.includes('FROM platform_users WHERE id = ?')) {
        return [[{
          id: 2,
          email: 'admin@example.test',
          display_name: 'Administrateur',
          role: 'admin',
          status: 'active',
        }], []];
      }
      if (sql.includes('SELECT file_type, original_file_name')) {
        return [[{
          file_type: 'pdf',
          original_file_name: 'document.pdf',
        }], []];
      }
      if (sql.includes('SELECT chunk_index, file_data')) {
        return [[{
          chunk_index: 0,
          file_data: Buffer.from('%PDF-1.7\nreview'),
        }], []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
  });

  const token = signAccessToken(2, jwtSecret);
  const response = await fetch(`${app.baseUrl}/admin/books/42/file`, {
    headers: { Authorization: `Bearer ${token}` },
  });

  assert.equal(response.status, 200);
  assert.match(response.headers.get('content-disposition'), /document\.pdf/);
  assert.equal(await response.text(), '%PDF-1.7\nreview');
});

test('reader library only lists books with confirmed purchases', async (t) => {
  const app = await startServer(t, {
    execute: async (sql) => {
      if (sql.includes('FROM platform_users WHERE id = ?')) {
        return [[{
          id: 9,
          email: 'reader@example.test',
          display_name: 'Lecteur',
          role: 'reader',
          status: 'active',
        }], []];
      }
      if (sql.includes("o.status = 'paid'")) {
        return [[{
          id: 42,
          title: 'Livre acheté',
          author_name: 'Auteur',
          file_type: 'pdf',
          price_amount: '8.00',
          currency: 'XOF',
        }], []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
  });
  const token = signAccessToken(9, jwtSecret);
  const response = await fetch(`${app.baseUrl}/purchases`, {
    headers: { Authorization: `Bearer ${token}` },
  });

  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.books.length, 1);
  assert.equal(result.books[0].title, 'Livre acheté');
});

test('administrator can remove a published book from the catalogue', async (t) => {
  let archivedBookId;
  const app = await startServer(t, {
    execute: async (sql, parameters) => {
      if (sql.includes('FROM platform_users WHERE id = ?')) {
        return [[{
          id: 2,
          email: 'admin@example.test',
          display_name: 'Administrateur',
          role: 'admin',
          status: 'active',
        }], []];
      }
      if (sql.includes("UPDATE platform_books SET status = 'archived'")) {
        archivedBookId = parameters[0];
        return [{ affectedRows: 1 }, []];
      }
      throw new Error(`Requête non prévue dans le test : ${sql}`);
    },
  });
  const token = signAccessToken(2, jwtSecret);
  const response = await fetch(`${app.baseUrl}/admin/books/42`, {
    method: 'DELETE',
    headers: { Authorization: `Bearer ${token}` },
  });

  assert.equal(response.status, 200);
  assert.equal(archivedBookId, 42);
  assert.equal((await response.json()).message, 'Livre retiré du catalogue.');
});

test('password reset reports when email delivery is not configured', async (t) => {
  const app = await startServer(t, {
    execute: async () => {
      throw new Error('Un e-mail non configuré ne doit pas interroger MySQL.');
    },
  });
  const response = await fetch(`${app.baseUrl}/auth/forgot-password`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'reader@example.test' }),
  });

  assert.equal(response.status, 503);
  assert.equal((await response.json()).error, 'PASSWORD_RESET_NOT_CONFIGURED');
});
