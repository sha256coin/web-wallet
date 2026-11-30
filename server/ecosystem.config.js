// pm2 start ecosystem.config.js
module.exports = {
  apps: [
    {
      // Hosts the Flutter web wallet on 127.0.0.1:WALLET_PORT, behind nginx /web-wallet/
      name: "web-wallet",
      script: "src/server.js",
      cwd: __dirname,
      exec_mode: "fork",
      autorestart: true,
      watch: false,
    },
  ],
};
