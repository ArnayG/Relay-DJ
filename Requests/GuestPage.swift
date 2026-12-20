enum GuestPage {
    static let form=wrap("""
        <h1>Request a song</h1>
        <form method="post" autocomplete="off">
          <label for="title">Song title</label>
          <input id="title" name="title" placeholder="We Found Love" required maxlength="96" enterkeyhint="next">
          <label for="artist">Artist <small>Optional</small></label>
          <input id="artist" name="artist" placeholder="Rihanna" maxlength="96" enterkeyhint="send">
          <button>Send to DJ</button>
        </form>
        <p>Only the DJ sees your request. No names needed.</p>
        """)
    static func notice(_ heading:String,_ description:String)->String {
        // Only static messages are passed here. No submitted text is echoed.
        wrap("<h1>\(heading)</h1><p>\(description)</p><a href=\"\">Back to requests</a>")
    }
    private static func wrap(_ body:String)->String {
        """
        <!doctype html><html lang="en"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <title>Song requests · Relay</title><meta name="theme-color" content="#161719">
        <style>
        *{box-sizing:border-box}
        body{margin:0;background:#1d1e20;color:#f5f4eb;font:17px/1.4 "Helvetica Neue",Arial,sans-serif}
        main{width:min(100% - 44px,410px);margin:auto;padding-bottom:env(safe-area-inset-bottom)}
        header{position:relative;height:clamp(110px,25svh,220px);overflow:hidden;background:#161719;box-shadow:0 1px #4b4c4f, inset 0 -3px #0c0d0e}
        .record{position:absolute;left:50%;top:-46px;transform:translateX(-50%);display:grid;place-items:center;
          width:390px;height:300px;border-radius:100%;background:repeating-radial-gradient(ellipse closest-side,#101112 0 3px,#282a2c 3px 4px,#161819 4px 7px);
          border:5px solid #111;outline:1px solid #414447;box-shadow:0 6px 18px #000}
        .label{width:160px;height:140px;display:grid;place-items:center;background:#e4dbc4;color:#202423;border-radius:50%;overflow:hidden;
          font:bold 36px/1 Impact,"Helvetica Neue",Arial,sans-serif;letter-spacing:-2px}
        .label::before,.label::after{content:"";width:100%;height:42px;display:block;background:repeating-linear-gradient(18deg,#e4dbc4 0 4px,#257c93 4px 7px)}
        .label::after{background:#c94c32;border-radius:0 0 70px 70px}
        h1{font-size:clamp(29px,8vw,36px);line-height:1.1;letter-spacing:-1.2px;margin:28px 0}
        label{display:block;margin:18px 0 6px;font-weight:500}
        small{color:#b8b9b5;float:right;font-size:14px}
        input,button{appearance:none;display:block;width:100%;border-radius:5px;font:inherit;background:#0c0d0e;color:#f5f4eb;padding:13px 14px;border:1px solid #08090a;box-shadow:0 1px #48494b,inset 0 2px 3px #020203}
        input::placeholder{color:#8e908f}
        button{margin:26px 0 18px;background:linear-gradient(#82d1e9,#5caecb);box-shadow:0 3px #08090a,inset 0 2px #b0e7fa;color:#0c0d0e;font-weight:700;cursor:pointer}
        button:active{transform:translateY(2px);box-shadow:inset 0 2px 4px #346b81}
        :focus-visible{outline:2px solid #ffad55;outline-offset:3px}
        p{color:#b8b9b5;font-size:15px;max-width:32ch;margin:18px 0 24px}
        a{color:#67bcd9}
        @media(max-height:650px){header{height:80px}.record{top:-108px}h1{margin:20px 0}}
        @media(max-height:450px){header{display:none}}
        </style></head><body><header aria-hidden="true"><div class="record"><div class="label">RELAY</div></div></header>
        <main>\(body)</main></body></html>
        """
    }
}
