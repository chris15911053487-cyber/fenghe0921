-- =====================================================================
-- 应收暂估 AR01 / AR02 并进新框架（用户 2026-12-01，替代 reports/MTC_RPT_FI4103 的计提和插件生成凭证）。离线写，未编译。
-- 口径：截至期末已交货未开票（只按单据日期截止，期末之后才开票、关闭的交货照样计提），含非库存物料；样品不计提；
--       国内 / 国外按销售订单类型的客户类型（同 AR03 / AR04）；本币 = 原币 × 交货单汇率（同 FI4103）。
-- 部署：直接双击 部署包/部署.bat（全部部署.sql 已含本次全部改动：新表不存在就建，CREATE OR REPLACE 的过程 / 函数和种子都会重新执行）；
-- 不用部署包时按下面的顺序手工执行：
--   1. 执行本文件（新表、凭证表加列、科目和参数种子、PRE-32、PRE-33）
--   2. 重新执行 08_precheck.sql（新函数 F_SALES_OPEN，F_GOODS_OPEN 改为在它上面取库存物料，PRE-27 范围、PRE-32、PRE-33）
--   3. 重新执行 16_p70_jdt.sql（P72 新增，P70 按客户 / 外币汇总，POST-08 / POST-12）
--   4. 重新执行 10_run_entry.sql（P_RUN 调 P72）
--   5. 重新执行 21_reports.sql（R25 应收暂估明细表），再 python3 新框架/tools/sl_import_queries.py 登记 R25
--   6. CALL "MTC_CA_P_META_SYNC"()
-- B1 里要改（计算参数 @MTC_CA_PARAM，B1 的值优先于这里的种子）：
--   · JV_REV_TRANSCODES 加 AR01,AR02（生成凭单时下月初冲销）
--   · COST_TRANSCODES 加 AR01,AR02
-- 执行台服务器模式要更新 dev_server.py（生成凭单写客户 ShortName、外币），重新 pack_server.py 打包。
-- 切换后旧 FI4103 不要再生成 AR01 / AR02（同一账期 B1 已有 AR01 / AR02 时，执行台“生成凭单”会提示 B1 已有、不生成）。
-- =====================================================================
CREATE COLUMN TABLE "MTC_CA_R_AR_ACCR" (
    "FcCode" NVARCHAR(10) NOT NULL, "RunType" NVARCHAR(1) NOT NULL, "Scenario" NVARCHAR(30) NOT NULL, "RunId" BIGINT NOT NULL,
    "ObjType"    NVARCHAR(20)   NOT NULL,
    "DocEntry"   INTEGER        NOT NULL,
    "LineNum"    INTEGER        NOT NULL,
    "DocNum"     INTEGER,
    "DocDate"    DATE,
    "CardCode"   NVARCHAR(50),
    "SalType"    NVARCHAR(100),
    "CustType"   NVARCHAR(20),
    "IsSample"   NVARCHAR(1)    NOT NULL DEFAULT 'N',
    "ItemCode"   NVARCHAR(50),
    "InvntItem"  NVARCHAR(1),
    "DocQty"     DECIMAL(19,6),
    "InvQty"     DECIMAL(19,6),
    "RetQty"     DECIMAL(19,6),
    "OpenQty"    DECIMAL(19,6),
    "DocCur"     NVARCHAR(3),
    "DocRate"    DECIMAL(19,6),
    "Price"      DECIMAL(19,6),
    "PriceAfVAT" DECIMAL(19,6),
    "NetFC"      DECIMAL(19,2),
    "VatFC"      DECIMAL(19,2),
    "GrossFC"    DECIMAL(19,2),
    "NetLC"      DECIMAL(19,2),
    "VatLC"      DECIMAL(19,2),
    "GrossLC"    DECIMAL(19,2),
    "RevAcct"    NVARCHAR(15),
    "TransCode"  NVARCHAR(10),
    "ArAcct"     NVARCHAR(15),
    PRIMARY KEY ("RunId", "ObjType", "DocEntry", "LineNum")
)
@@
COMMENT ON TABLE "MTC_CA_R_AR_ACCR" IS '应收暂估（截至期末已交货未开票），一行 = 一条未清交货 / 独立退货行（含非库存物料）；AR01 / AR02 凭证的来源，口径同 reports/MTC_RPT_FI4103 但按单据日期截止'
@@
DO BEGIN
    DECLARE n INT;
    SELECT COUNT(*) INTO n FROM SYS.TABLE_COLUMNS
     WHERE SCHEMA_NAME = CURRENT_SCHEMA AND TABLE_NAME = 'MTC_CA_R_JDT_SRC' AND COLUMN_NAME = 'CardCode';
    IF :n = 0 THEN
        EXEC 'ALTER TABLE "MTC_CA_R_JDT_SRC" ADD ("CardCode" NVARCHAR(50), "FcCur" NVARCHAR(3), "FcAmount" DECIMAL(19,2))';
    END IF;
    SELECT COUNT(*) INTO n FROM SYS.TABLE_COLUMNS
     WHERE SCHEMA_NAME = CURRENT_SCHEMA AND TABLE_NAME = 'MTC_CA_R_JDT' AND COLUMN_NAME = 'CardCode';
    IF :n = 0 THEN
        EXEC 'ALTER TABLE "MTC_CA_R_JDT" ADD ("CardCode" NVARCHAR(50), "FcCur" NVARCHAR(3), "FcDebit" DECIMAL(19,2), "FcCredit" DECIMAL(19,2))';
    END IF;
END
@@
UPSERT "MTC_CA_C_ACCT" ("Usage", "FromFc", "ToFc", "AcctCode", "Descr") VALUES ('AR_ACCR_DOM', '0000-00', '9999-99', '112203', '应收暂估-国内客户（AR01 借方，按客户；同旧 FI4103，2026-12-01）') WITH PRIMARY KEY
@@
UPSERT "MTC_CA_C_ACCT" ("Usage", "FromFc", "ToFc", "AcctCode", "Descr") VALUES ('AR_ACCR_EXP', '0000-00', '9999-99', '112204', '应收暂估-国外客户（AR02 借方，按客户；同旧 FI4103，2026-12-01）') WITH PRIMARY KEY
@@
UPSERT "MTC_CA_C_ACCT" ("Usage", "FromFc", "ToFc", "AcctCode", "Descr") VALUES ('AR_ACCR_VAT', '0000-00', '9999-99', '22210106', '应收暂估销项税（AR01 / AR02 贷方；同旧 FI4103，2026-12-01）') WITH PRIMARY KEY
@@
UPSERT "MTC_CA_C_PARAM" ("ParamCode", "FromFc", "ToFc", "Value", "DataType", "Descr") VALUES ('COST_TRANSCODES', '0000-00', '9999-99', ',MR01,MR02,YF01,PP01,WW01,IO01,IO02,PP04,PP05,WW03,DN01,DN02,DN03,DN04,AR01,AR02,AR03,AR04,JZ01,JZ03,JZ04,JZ05,PUR1,PUR2,PUR3,PUR4,PUR5,', 'LIST', '由成本模块生成的凭证代码：PP04 汇总 5101 时不再从总账取这些凭证（新框架自己生成），避免重复') WITH PRIMARY KEY
@@
UPSERT "MTC_CA_C_PARAM" ("ParamCode", "FromFc", "ToFc", "Value", "DataType", "Descr") VALUES ('JV_REV_TRANSCODES', '0000-00', '9999-99', ',AR01,AR02,AR03,AR04,', 'LIST', '生成 SAP 凭单时下月初自动冲销的凭证代码：凭单勾选冲销（OBTF.AutoStorno），冲销日期 = 下一账期第一天；同旧 COJZ_01/03 的 U_IsRev（用户 2026-10-19）；AR01 / AR02 应收暂估同旧 FI4103 下月冲销（2026-12-01）') WITH PRIMARY KEY
@@
UPSERT "MTC_CA_C_PARAM_DEF" ("ParamCode", "Target", "Category", "SortNo", "CnName", "DataType", "Choices", "Hint") VALUES ('JV_REV_TRANSCODES', 'PARAM', '凭证与对账', 420, '凭单下月初自动冲销的凭证代码', 'LIST', NULL, '凭证代码逗号分隔，如 AR01,AR02,AR03,AR04') WITH PRIMARY KEY
@@
UPSERT "MTC_CA_C_CHECK" ("CheckId", "Stage", "SortNo", "Title", "Purpose", "IsBlock", "Scene") VALUES ('PRE-27', 'PRE', 270, '销售单据没有客户类型', '本期交货 / 退货 / 应收发票 / 贷项，以及截至期末仍未开票的交货 / 独立退货，销售订单类型（U_SalOrdType）在 @MTC_SALORDTYPE 中没有或客户类型不是国内客户 / 国外客户：DN03 取不到 6401 科目，AR03/AR04 不计提，样品 DN02/DN04 不生成（用户 2026-10-15 阻断）；未开票的行含非库存物料，AR01/AR02 应收暂估同样按客户类型分国内 / 国外（2026-12-01）', 'Y', 'S12') WITH PRIMARY KEY
@@
UPSERT "MTC_CA_C_CHECK" ("CheckId", "Stage", "SortNo", "Title", "Purpose", "IsBlock", "Scene") VALUES ('PRE-32', 'PRE', 320, '交货 / 退货行手工关闭', '交货或销售退货行在 B1 里已关闭（含整张单据关闭），但按截至今天的开票、退货算仍有未清数量：没开票、没退货就关掉了。发出商品和 AR01–AR04 只按单据日期截止、不看行状态，这类行会一直被计提，140601、112203 / 112204 一直挂账。只列交货日期在本期末及以前的行。用户说明不会出现，只警告（用户 2026-12-01）', 'N', 'S12') WITH PRIMARY KEY
@@
UPSERT "MTC_CA_C_CHECK" ("CheckId", "Stage", "SortNo", "Title", "Purpose", "IsBlock", "Scene") VALUES ('PRE-33', 'PRE', 330, '退货请求', '业务会用 退货请求（基于交货）→ 销售退货。发出商品和 AR01–AR04 只认基于交货的退货，经退货请求的退货不冲减原交货。列出截至期末：① 退货请求未清（货还没退回，原交货仍按未清计提，正常，提醒）；② 已经经退货请求做了销售退货、仍在计提范围的退货行（原交货仍按未清计提、退货按独立退货负数计提，两行一直挂着，退货成本可能和原交货不一致）。只警告（用户 2026-12-01）', 'N', 'S12') WITH PRIMARY KEY
@@
