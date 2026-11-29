// Konstanten aus dem Original (vsda 1.4.4, VS Code 1.148.0)
// automatisch extrahiert aus vsda_bg.wasm (Data-Section) bzw. vsda.node (.data.rel.ro)
// Achtung: die Byte-Inhalte sind exakt zu uebernehmen (ASCII-only, kein Escaping noetig).
pub const LICENSES: [&str; 10] = [
    r#"You may only use the C/C++ Extension for Visual Studio Code and C# Extension for Visual Studio Code"#,
    r#"with Visual Studio Code, Visual Studio or Xamarin Studio software to help you develop and test your applications."#,
    r#"The software is licensed, not sold."#,
    r#"This agreement only gives you some rights to use the software."#,
    r#"Microsoft reserves all other rights"#,
    r#"You may not work around any technical limitations in the software;"#,
    r#"reverse engineer, decompile or disassemble the software"#,
    r#"remove, minimize, block or modify any notices of Microsoft or "#,
    r#"its suppliers in the software share, publish, rent, or lease "#,
    r#"the software, or provide the software as a stand-alone hosted as solution for others to use."#,
];

pub const SALTS: [&str; 10] = [
    r#"V+y,(H`v&A\@x+;4GuK<$z]..?8#wVZn'*+}j1E\$k0$/lvkpb846K:kf"CI\Yl*d4 / .R,{ "#,
    r#"B%&BH</'e{U`>F>ks3lkgSX>ETq{Vsu-i<kVc})P(H`wKlTvuPED>BLAX)C0X1sN\[u4,H"#,
    r#"bk@wJr&7h+N\`Jfk4D$nbcdKen^VkOH<'KN:%uVO'G3ev#).$gM$r/==qtY]PJ["#,
    r#".owCo\1\B:964'42){c0<q,>\\1" - !@1w}Xt"#,
    r#"V'+|i5?}]WPLSze1WE6;'}Tg;83v8V2z}ov&x*"#,
    r#"$Xjm#X:vcKdYn0VnkrLQDOwy"; .3RBSW%RIdLOZ7(GKR / 1>(wcime:5qDs ? [l5b5DKR = 9"#,
    r#"1UHJ^7Qt.SPtc<Q>6>#$jE+>>e"P*Mb | bL / `H5'h7nP:ow + }zaqDB2,"\(86Xa"#,
    r#";JNC{6bB,>R2GMy>t!&J^RSy}22@yP8|Q;ph:\mjV=xL#y')y+N|c"#,
    r#"/vJ{#Oc$xgduO$\6UR>C_5s?M2X[eXma:)UyrxbK"#,
    r#"?MY",4_b9Lp"yqGu37h4.}]w#(vbN0cK^?R]"v<XFg$\NZ`[K6"#,
];
