import assert from 'node:assert/strict';
import test from 'node:test';
import { createSasPayClient } from '../src/payments/saspay.js';
import { loadDatabaseConfig, loadServerConfig } from '../src/config.js';

test('SasPay creates a hosted checkout and unwraps its API response', async () => {
  const requests = [];
  const client = createSasPayClient({
    secretKey: 'sk_test_local-test-key',
    fetchImpl: async (url, options) => {
      requests.push({ url, options });
      return {
        ok: true,
        status: 201,
        json: async () => ({
          success: true,
          data: {
            id: 'session-123',
            checkout_url: 'https://sandbox-checkout.saspay.me/checkout/test',
            status: 'PENDING',
          },
        }),
      };
    },
  });

  const checkout = await client.createCheckout({
    orderId: 7,
    amount: 1250,
    currency: 'XOF',
    description: 'Livre de test',
    returnUrl: 'https://api.example.test/api/payments/return?orderId=7',
    customer: { email: 'lecteur@example.test', name: 'Lecteur test' },
  });

  assert.deepEqual(checkout, {
    sessionId: 'session-123',
    paymentUrl: 'https://sandbox-checkout.saspay.me/checkout/test',
  });
  assert.equal(
    requests[0].url,
    'https://sandbox-api.saspay.me/api/v1/checkout-sessions/',
  );
  assert.equal(
    requests[0].options.headers.Authorization,
    'Bearer sk_test_local-test-key',
  );
  assert.deepEqual(JSON.parse(requests[0].options.body), {
    amount: '1250.00',
    currency: 'XOF',
    description: 'Livre de test',
    customer_email: 'lecteur@example.test',
    customer_name: 'Lecteur test',
    country: 'BJ',
    metadata: { order_id: '7' },
    return_url: 'https://api.example.test/api/payments/return?orderId=7',
  });
});

test('SasPay checks hosted session status and verifies the associated payment', async () => {
  const urls = [];
  const client = createSasPayClient({
    secretKey: 'sk_test_local-test-key',
    fetchImpl: async (url) => {
      urls.push(url);
      const body = url.includes('/status/')
        ? { data: { status: 'PAID', transaction_id: 'payment-456' } }
        : { data: { id: 'payment-456', status: 'SUCCESS' } };
      return { ok: true, status: 200, json: async () => body };
    },
  });

  assert.deepEqual(
    await client.getCheckoutStatus('session-123'),
    { status: 'PAID', transaction_id: 'payment-456' },
  );
  assert.deepEqual(
    await client.verifyPayment('payment-456'),
    { id: 'payment-456', status: 'SUCCESS' },
  );
  assert.deepEqual(urls, [
    'https://sandbox-api.saspay.me/api/v1/checkout-sessions/session-123/status/',
    'https://sandbox-api.saspay.me/api/v1/payments/payment-456/verify/',
  ]);
});

test('SasPay only returns HTTPS checkout links on the expected environment host', async () => {
  for (const checkoutUrl of [
    'http://sandbox-checkout.saspay.me/checkout/test',
    'https://attacker.example/checkout/test',
  ]) {
    const client = createSasPayClient({
      secretKey: 'sk_test_local-test-key',
      fetchImpl: async () => ({
        ok: true,
        status: 201,
        json: async () => ({
          data: { id: 'session-123', checkout_url: checkoutUrl },
        }),
      }),
    });

    await assert.rejects(
      client.createCheckout({
        orderId: 7,
        amount: 1250,
        currency: 'XOF',
        description: 'Livre de test',
        customer: { email: 'lecteur@example.test', name: 'Lecteur test' },
      }),
      /lien de paiement sécurisé/,
    );
  }
});

test('SasPay live mode requires an explicit live key and uses live endpoints', async () => {
  assert.throws(
    () => createSasPayClient({ secretKey: 'sk_test_' }),
    /sk_test_/,
  );
  for (const paymentUrl of [
    'https://checkout.saspay.me/checkout/live',
    'https://pay.saspay.me/checkout/live',
  ]) {
    const client = createSasPayClient({
      secretKey: 'sk_live_local-test-key',
      environment: 'live',
      fetchImpl: async (url) => {
        assert.equal(url, 'https://api.saspay.me/api/v1/checkout-sessions/');
        return {
          ok: true,
          status: 201,
          json: async () => ({
            id: 'session-live',
            checkout_url: paymentUrl,
          }),
        };
      },
    });

    const checkout = await client.createCheckout({
      orderId: 8,
      amount: 500,
      currency: 'XOF',
      description: 'Livre en production',
      customer: { email: 'lecteur@example.test', name: 'Lecteur test' },
    });
    assert.equal(checkout.paymentUrl, paymentUrl);
  }

  assert.throws(
    () => createSasPayClient({
      secretKey: 'sk_test_local-test-key',
      environment: 'live',
    }),
    /sk_live_/,
  );
});

test('blank optional SasPay variables default to sandbox without blocking startup', () => {
  const config = loadServerConfig({
    MYSQL_USER: 'test',
    MYSQL_PASSWORD: '',
    JWT_SECRET: 'test-secret-with-more-than-thirty-two-characters',
    SASPAY_SECRET_KEY: '',
  });

  assert.equal(config.SASPAY_SECRET_KEY, undefined);
  assert.equal(config.SASPAY_ENVIRONMENT, 'sandbox');
  assert.throws(
    () => loadServerConfig({
      MYSQL_USER: 'test',
      JWT_SECRET: 'test-secret-with-more-than-thirty-two-characters',
      SASPAY_SECRET_KEY: 'sk_live_wrong-environment',
    }),
    /sk_test_/,
  );
  assert.equal(
    loadServerConfig({
      MYSQL_USER: 'test',
      JWT_SECRET: 'test-secret-with-more-than-thirty-two-characters',
      SASPAY_ENVIRONMENT: 'live',
      SASPAY_SECRET_KEY: 'sk_live_local-test-key',
    }).SASPAY_ENVIRONMENT,
    'live',
  );
});

test('database TLS is disabled locally by default and can be enabled for TiDB', () => {
  assert.equal(loadDatabaseConfig({ MYSQL_USER: 'test' }).MYSQL_SSL, false);
  assert.equal(
    loadDatabaseConfig({ MYSQL_USER: 'test', MYSQL_SSL: 'true' }).MYSQL_SSL,
    true,
  );
});
