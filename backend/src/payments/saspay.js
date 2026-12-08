const environments = {
  sandbox: {
    api: 'https://sandbox-api.saspay.me/api/v1',
    checkoutHosts: ['sandbox-checkout.saspay.me'],
    keyPrefix: 'sk_test_',
  },
  live: {
    api: 'https://api.saspay.me/api/v1',
    checkoutHosts: ['checkout.saspay.me', 'pay.saspay.me'],
    keyPrefix: 'sk_live_',
  },
};

function responseData(payload) {
  return payload?.data ?? payload;
}

export function createSasPayClient({
  secretKey,
  environment = 'sandbox',
  fetchImpl = fetch,
}) {
  const settings = environments[environment];
  if (!settings) throw new TypeError('Environnement SasPay invalide.');
  if (
    typeof secretKey !== 'string'
    || !secretKey.startsWith(settings.keyPrefix)
    || secretKey.length <= settings.keyPrefix.length
  ) {
    throw new TypeError(
      `La clé SasPay doit commencer par ${settings.keyPrefix} pour cet environnement.`,
    );
  }

  async function request(resourcePath, options = {}) {
    let response;
    try {
      response = await fetchImpl(`${settings.api}${resourcePath}`, {
        ...options,
        signal: AbortSignal.timeout(15000),
        headers: {
          Authorization: `Bearer ${secretKey}`,
          Accept: 'application/json',
          ...(options.body ? { 'Content-Type': 'application/json' } : {}),
          ...options.headers,
        },
      });
    } catch {
      throw new Error('Le service de paiement SasPay est injoignable.');
    }

    let payload;
    try {
      payload = await response.json();
    } catch {
      throw new Error('Réponse invalide du service de paiement SasPay.');
    }
    if (!response.ok || payload?.success === false) {
      const code = payload?.error?.code ?? payload?.code ?? response.status;
      throw new Error(`SasPay a refusé la requête (${code}).`);
    }
    return responseData(payload);
  }

  function checkoutUrl(value) {
    let url;
    try {
      url = new URL(value);
    } catch {
      throw new Error('SasPay n’a pas retourné de lien de paiement valide.');
    }
    if (
      url.protocol !== 'https:'
      || !settings.checkoutHosts.includes(url.hostname)
    ) {
      throw new Error('SasPay n’a pas retourné de lien de paiement sécurisé.');
    }
    return url.toString();
  }

  return {
    async createCheckout({
      amount,
      currency,
      description,
      customer,
      returnUrl,
      orderId,
    }) {
      const session = await request('/checkout-sessions/', {
        method: 'POST',
        body: JSON.stringify({
          amount: Number(amount).toFixed(2),
          currency,
          description,
          customer_email: customer.email,
          customer_name: customer.name,
          country: 'BJ',
          metadata: { order_id: String(orderId) },
          ...(returnUrl ? { return_url: returnUrl } : {}),
        }),
      });
      if (typeof session?.id !== 'string' || session.id.length === 0) {
        throw new Error('SasPay n’a pas retourné de session de paiement valide.');
      }
      return {
        sessionId: session.id,
        paymentUrl: checkoutUrl(session.checkout_url),
      };
    },

    async getCheckoutStatus(sessionId) {
      const status = await request(
        `/checkout-sessions/${encodeURIComponent(sessionId)}/status/`,
      );
      if (typeof status?.status !== 'string') {
        throw new Error('SasPay n’a pas retourné le statut de la session.');
      }
      return status;
    },

    async getCheckoutSession(sessionId) {
      const session = await request(
        `/checkout-sessions/${encodeURIComponent(sessionId)}/`,
      );
      return {
        ...session,
        checkout_url: checkoutUrl(session?.checkout_url),
      };
    },

    async verifyPayment(paymentId) {
      return request(
        `/payments/${encodeURIComponent(paymentId)}/verify/`,
      );
    },
  };
}
