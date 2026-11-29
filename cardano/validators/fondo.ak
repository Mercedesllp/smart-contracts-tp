//// fondo.ak — C2 · Other redeemer.
////
//// MATERIAL DEL TRABAJO FINAL. La version vulnerable es DELIBERADAMENTE insegura.
////
//// Un fondo comun de inversion: la gente deposita ADA y recibe CUOTAS (un token
//// nativo) que representan su parte del fondo. Despues quema cuotas y retira la
//// parte proporcional. Dos scripts:
////
////   - `fondo` (spend): el UTXO del fondo, identificado por un NFT. Su datum
////     guarda cuantas cuotas hay en circulacion: el estado cambia en cada tx.
////     Tiene TRES redeemers:
////       * `Depositar { monto }`  (fuerte): entra ADA, se emiten las cuotas
////                                 proporcionales, y ni una mas.
////       * `Retirar { cuotas }`   (fuerte): se queman cuotas, sale la parte
////                                 proporcional de ADA.
////       * `Donar`                (debil): cualquiera suma ADA al fondo (por
////                                 ejemplo, las recompensas de staking). Sube el
////                                 valor de cada cuota. No mira el mint: "donar
////                                 no tiene nada que ver con las cuotas".
////
////   - `emision_cuotas` (mint): la politica de las cuotas. No cuenta nada por su
////     cuenta: exige que el NFT del fondo se gaste en la misma tx, y DELEGA en
////     `fondo` el chequeo de cuantas cuotas se emiten... ASUMIENDO que va a correr
////     con `Depositar` o `Retirar`.
////
//// El bug: nadie obliga a eso. El atacante gasta el fondo con `Donar` (1 ADA) y
//// en la misma tx emite un billon de cuotas. El camino debil lo deja pasar; el
//// fuerte (`Depositar`) lo prohibe. En una segunda tx, por el camino fuerte
//// (`Retirar`), quema esas cuotas y se lleva todo el fondo.
////
//// Igual que el caso de MLabs, la logica de un script descansa en un redeemer de
//// OTRO script sin exigirlo. A diferencia de ese caso, el que asume es una
//// minting policy, y lo que se saltea es el control de emision de un token.
////
//// El fix (`emision_cuotas`): mirar en `tx.redeemers` con que redeemer se gasta
//// el fondo y exigir explicitamente `Depositar` o `Retirar`. Es la misma idea que
//// el `else(_) { fail }` de la Clase 4: enumerar lo que se acepta, en vez de
//// asumir que solo va a llegar lo esperado.

use aiken/collection/list
use aiken/collection/pairs
use aiken/fuzz
use cardano/address.{from_script}
use cardano/assets.{PolicyId}
use cardano/transaction.{
  InlineDatum, Input, Output, OutputReference, ScriptPurpose, Spend, Transaction,
  placeholder, resolve_input,
}

// ---------------------------------------------------------------------------
// Tipos
// ---------------------------------------------------------------------------

pub type Fondo {
  /// cuotas en circulacion
  total_cuotas: Int,
}

pub type RedeemerFondo {
  /// entra `monto` lovelace y se emiten las cuotas que corresponden
  Depositar { monto: Int }
  /// se queman `cuotas` y sale la parte proporcional
  Retirar { cuotas: Int }
  /// cualquiera agrega ADA al fondo
  Donar
}

// El redeemer de la politica es `Void`: no elige nada, delega en el fondo.

/// Nombre del token de las cuotas.
const nombre_cuota: ByteArray = "CUOTA"

// ---------------------------------------------------------------------------
// Logica auxiliar comun
// ---------------------------------------------------------------------------

fn datum_fondo(output: Output) -> Fondo {
  expect InlineDatum(d) = output.datum
  expect fondo: Fondo = d
  fondo
}

// El output que vuelve al fondo: exactamente uno, en la misma direccion.
fn salida_del_fondo(entrada: Output, tx: Transaction) -> Output {
  expect [salida] =
    list.filter(tx.outputs, fn(o: Output) { o.address == entrada.address })
  salida
}

// Cuantas cuotas se emiten (positivo) o queman (negativo) en la tx.
fn cuotas_minteadas(tx: Transaction, politica_cuotas: PolicyId) -> Int {
  assets.quantity_of(tx.mint, politica_cuotas, nombre_cuota)
}

// ---------------------------------------------------------------------------
// fondo — los tres redeemers
// ---------------------------------------------------------------------------

// Depositar (FUERTE): entra `monto`, se emiten monto * total / valor cuotas,
// el datum las suma, y el mint es EXACTAMENTE ese numero.
fn puede_depositar(
  fondo: Fondo,
  monto: Int,
  own_ref: OutputReference,
  tx: Transaction,
  politica_cuotas: PolicyId,
) -> Bool {
  let entrada = resolve_input(tx.inputs, own_ref)
  let salida = salida_del_fondo(entrada, tx)
  let valor = assets.lovelace_of(entrada.value)
  let cuotas = monto * fondo.total_cuotas / valor
  and {
    monto > 0,
    assets.lovelace_of(salida.value) == valor + monto,
    datum_fondo(salida).total_cuotas == fondo.total_cuotas + cuotas,
    cuotas_minteadas(tx, politica_cuotas) == cuotas,
  }
}

// Retirar (FUERTE): se queman `cuotas`, sale cuotas * valor / total lovelace,
// el datum las resta. Las cuotas son al portador: quien las tiene, retira.
fn puede_retirar(
  fondo: Fondo,
  cuotas: Int,
  own_ref: OutputReference,
  tx: Transaction,
  politica_cuotas: PolicyId,
) -> Bool {
  let entrada = resolve_input(tx.inputs, own_ref)
  let salida = salida_del_fondo(entrada, tx)
  let valor = assets.lovelace_of(entrada.value)
  let pago = cuotas * valor / fondo.total_cuotas
  and {
    cuotas > 0,
    cuotas <= fondo.total_cuotas,
    assets.lovelace_of(salida.value) == valor - pago,
    datum_fondo(salida).total_cuotas == fondo.total_cuotas - cuotas,
    cuotas_minteadas(tx, politica_cuotas) == -cuotas,
  }
}

// Donar (DEBIL): el fondo vuelve con mas ADA y las mismas cuotas en circulacion.
// Por si solo esta bien: no mira el mint porque "donar no emite cuotas". El
// problema es que la politica de las cuotas no sabe que este camino existe.
fn puede_donar(fondo: Fondo, own_ref: OutputReference, tx: Transaction) -> Bool {
  let entrada = resolve_input(tx.inputs, own_ref)
  let salida = salida_del_fondo(entrada, tx)
  and {
    assets.lovelace_of(salida.value) > assets.lovelace_of(entrada.value),
    datum_fondo(salida).total_cuotas == fondo.total_cuotas,
  }
}

validator fondo_comun(politica_cuotas: PolicyId) {
  spend(
    datum: Option<Fondo>,
    redeemer: RedeemerFondo,
    utxo: OutputReference,
    self: Transaction,
  ) {
    expect Some(f) = datum
    when redeemer is {
      Depositar { monto } -> puede_depositar(f, monto, utxo, self, politica_cuotas)
      Retirar { cuotas } -> puede_retirar(f, cuotas, utxo, self, politica_cuotas)
      Donar -> puede_donar(f, utxo, self)
    }
  }

  else(_) {
    fail
  }
}

// ---------------------------------------------------------------------------
// emision_cuotas — VERSION VULNERABLE
// ---------------------------------------------------------------------------

fn tiene_nft(i: Input, politica_nft: PolicyId, nombre_nft: ByteArray) -> Bool {
  assets.quantity_of(i.output.value, politica_nft, nombre_nft) == 1
}

// VULNERABLE: "el NFT del fondo se gasta en esta tx, entonces el fondo ya chequeo
// cuantas cuotas se emiten". Asume el redeemer: no mira con cual se gasta.
fn puede_mintear_vulnerable(
  tx: Transaction,
  politica_nft: PolicyId,
  nombre_nft: ByteArray,
) -> Bool {
  list.any(tx.inputs, fn(i: Input) { tiene_nft(i, politica_nft, nombre_nft) })
}

validator emision_cuotas_vulnerable(politica_nft: PolicyId, nombre_nft: ByteArray) {
  mint(_redeemer: Void, _policy_id: PolicyId, self: Transaction) {
    puede_mintear_vulnerable(self, politica_nft, nombre_nft)
  }

  else(_) {
    fail
  }
}

// ---------------------------------------------------------------------------
// emision_cuotas — VERSION ARREGLADA
// ---------------------------------------------------------------------------
//
// FIX: buscar el input con el NFT del fondo, buscar en `tx.redeemers` con que
// redeemer se gasta, y exigir explicitamente uno de los que controlan el mint.
//
// Impacto del fix:
//   - Prohibe un caso de uso legitimo: ya no se puede donar y emitir/quemar
//     cuotas en la misma tx (por ejemplo, un deposito que ademas deja una
//     propina al fondo). Hay que hacer dos tx.
//   - Cada redeemer nuevo que se le agregue al fondo queda afuera de la emision
//     hasta que se lo habilite aca a mano. Es lo que se quiere, pero hay que
//     acordarse.
//   - Acopla los dos scripts: la politica depende de la codificacion de
//     `RedeemerFondo` (el indice de cada constructor). Si se reordena el tipo,
//     se rompe.
//   - Es mas caro: recorre `tx.redeemers` y castea Data a `RedeemerFondo`. Las
//     ExUnits de `vuln_mint_deposito_legitimo_pasa` contra
//     `fix_mint_deposito_legitimo_pasa` en `aiken check` miden la diferencia.

// Los redeemers del fondo que controlan cuantas cuotas se emiten o queman.
fn controla_el_mint(r: RedeemerFondo) -> Bool {
  when r is {
    Depositar { .. } -> True
    Retirar { .. } -> True
    Donar -> False
  }
}

fn puede_mintear(
  tx: Transaction,
  politica_nft: PolicyId,
  nombre_nft: ByteArray,
) -> Bool {
  when
    list.find(tx.inputs, fn(i: Input) { tiene_nft(i, politica_nft, nombre_nft) })
  is {
    None -> False
    Some(fondo_in) ->
      when pairs.get_first(tx.redeemers, Spend(fondo_in.output_reference)) is {
        None -> False
        Some(data) -> {
          expect redeemer: RedeemerFondo = data
          controla_el_mint(redeemer)
        }
      }
  }
}

validator emision_cuotas(politica_nft: PolicyId, nombre_nft: ByteArray) {
  mint(_redeemer: Void, _policy_id: PolicyId, self: Transaction) {
    puede_mintear(self, politica_nft, nombre_nft)
  }

  else(_) {
    fail
  }
}

// ---------------------------------------------------------------------------
// Helpers de test
// ---------------------------------------------------------------------------

const politica_nft_test: ByteArray = #"6e6674"

const nombre_nft_test: ByteArray = "FONDO"

const politica_cuotas_test: ByteArray = #"c0c0"

const script_fondo: ByteArray = #"f0d0"

const tx_id: ByteArray =
  #"0000000000000000000000000000000000000000000000000000000000000000"

// El fondo arranca con 1.000 ADA de depositantes honestos y 1.000 millones de
// cuotas en circulacion (1 cuota = 1 lovelace).
const valor_inicial: Int = 1_000_000_000

const cuotas_iniciales: Int = 1_000_000_000

// Lo que "dona" el atacante para usar el camino debil: 1 ADA.
const donacion: Int = 1_000_000

// Lo que emite el atacante en la tx de la donacion: mil veces todo el fondo.
const cuotas_truchas: Int = 1_000_000_000_000

fn ref_fondo() -> OutputReference {
  OutputReference { transaction_id: tx_id, output_index: 0 }
}

// El UTXO del fondo: el ADA, el NFT y el datum con las cuotas en circulacion.
fn fondo_utxo(valor: Int, total_cuotas: Int) -> Output {
  let d: Data = Fondo { total_cuotas: total_cuotas }
  Output {
    address: from_script(script_fondo),
    value: assets.from_lovelace(valor)
      |> assets.add(politica_nft_test, nombre_nft_test, 1),
    datum: InlineDatum(d),
    reference_script: None,
  }
}

// La entrada de `tx.redeemers` que dice con que redeemer se gasta el fondo.
fn redeemer_del_fondo(r: RedeemerFondo) -> Pair<ScriptPurpose, Data> {
  let d: Data = r
  Pair(Spend(ref_fondo()), d)
}

// Una tx que gasta el fondo con el redeemer `r`, lo deja con `valor_despues` y
// `total_despues`, y emite (o quema, si es negativo) `mint` cuotas.
fn tx_con(
  r: RedeemerFondo,
  valor_antes: Int,
  total_antes: Int,
  valor_despues: Int,
  total_despues: Int,
  mint: Int,
) -> Transaction {
  Transaction {
    ..placeholder,
    inputs: [
      Input {
        output_reference: ref_fondo(),
        output: fondo_utxo(valor_antes, total_antes),
      },
    ],
    outputs: [fondo_utxo(valor_despues, total_despues)],
    mint: assets.from_asset(politica_cuotas_test, nombre_cuota, mint),
    redeemers: [redeemer_del_fondo(r)],
  }
}

fn fondo_inicial() -> Fondo {
  Fondo { total_cuotas: cuotas_iniciales }
}

// Deposito legitimo de 100 ADA: se emiten 100 millones de cuotas.
fn tx_deposito() -> Transaction {
  tx_con(
    Depositar { monto: 100_000_000 },
    valor_inicial,
    cuotas_iniciales,
    valor_inicial + 100_000_000,
    cuotas_iniciales + 100_000_000,
    100_000_000,
  )
}

// Retiro legitimo: se queman 100 millones de cuotas y salen 100 ADA.
fn tx_retiro() -> Transaction {
  tx_con(
    Retirar { cuotas: 100_000_000 },
    valor_inicial,
    cuotas_iniciales,
    valor_inicial - 100_000_000,
    cuotas_iniciales - 100_000_000,
    -100_000_000,
  )
}

// Tx 1 del ataque: dona 1 ADA y, en la misma tx, emite un billon de cuotas.
// El datum no cambia: el fondo "no se entera" de esas cuotas.
fn tx_ataque_con(r: RedeemerFondo) -> Transaction {
  tx_con(
    r,
    valor_inicial,
    cuotas_iniciales,
    valor_inicial + donacion,
    cuotas_iniciales,
    cuotas_truchas,
  )
}

fn tx_ataque() -> Transaction {
  tx_ataque_con(Donar)
}

// Tx 2 del ataque: por el camino fuerte, quema tantas cuotas como el fondo cree
// que hay en circulacion... y se lleva todo.
fn tx_vaciado() -> Transaction {
  tx_con(
    Retirar { cuotas: cuotas_iniciales },
    valor_inicial + donacion,
    cuotas_iniciales,
    0,
    0,
    -cuotas_iniciales,
  )
}

// ---------------------------------------------------------------------------
// Tests — lo que anda (parece correcto)
// ---------------------------------------------------------------------------

test fondo_depositar_legitimo_pasa() {
  puede_depositar(
    fondo_inicial(),
    100_000_000,
    ref_fondo(),
    tx_deposito(),
    politica_cuotas_test,
  )
}

test fondo_retirar_legitimo_pasa() {
  puede_retirar(
    fondo_inicial(),
    100_000_000,
    ref_fondo(),
    tx_retiro(),
    politica_cuotas_test,
  )
}

// Donar sin emitir nada: el uso para el que se penso el camino debil.
test fondo_donar_legitimo_pasa() {
  let tx =
    tx_con(
      Donar,
      valor_inicial,
      cuotas_iniciales,
      valor_inicial + donacion,
      cuotas_iniciales,
      0,
    )
  puede_donar(fondo_inicial(), ref_fondo(), tx)
}

// El camino fuerte PROHIBE emitir de mas: aportar 1 ADA con Depositar y emitir
// un billon de cuotas, rechazado.
test fondo_depositar_con_emision_inflada_falla() {
  let tx =
    tx_con(
      Depositar { monto: donacion },
      valor_inicial,
      cuotas_iniciales,
      valor_inicial + donacion,
      cuotas_iniciales + donacion,
      cuotas_truchas,
    )
  !puede_depositar(
    fondo_inicial(),
    donacion,
    ref_fondo(),
    tx,
    politica_cuotas_test,
  )
}

test vuln_mint_deposito_legitimo_pasa() {
  puede_mintear_vulnerable(tx_deposito(), politica_nft_test, nombre_nft_test)
}

// ---------------------------------------------------------------------------
// Tests que DESTAPAN la vulnerabilidad: OTHER REDEEMER (punto 4)
// ---------------------------------------------------------------------------
// En EUTXO el exploit es una transaccion. Cada test arma la tx del atacante y
// afirma que los scripts la aprueban. El test PASA, y ese pase ES el bug.

// Tx 1, vista por `fondo`: con Donar, aprueba. Solo mira que entre ADA y que el
// datum no cambie.
test poc_tx1_el_fondo_aprueba_la_donacion() {
  puede_donar(fondo_inicial(), ref_fondo(), tx_ataque())
}

// Tx 1, vista por `emision_cuotas_vulnerable`: el NFT del fondo se gasta, asi que
// aprueba emitir un billon de cuotas.
test poc_tx1_la_politica_vulnerable_aprueba_la_emision() {
  puede_mintear_vulnerable(tx_ataque(), politica_nft_test, nombre_nft_test)
}

// Tx 2: con una parte de esas cuotas, por el camino fuerte, se lleva TODO el
// fondo: los 1.000 ADA de los demas mas su propia "donacion".
test poc_tx2_vacia_el_fondo() {
  let tx = tx_vaciado()
  and {
    puede_retirar(
      fondo_inicial(),
      cuotas_iniciales,
      ref_fondo(),
      tx,
      politica_cuotas_test,
    ),
    puede_mintear_vulnerable(tx, politica_nft_test, nombre_nft_test),
    // sigue teniendo 999 veces el fondo original en cuotas sin usar
    cuotas_truchas - cuotas_iniciales > 0,
  }
}

// ---------------------------------------------------------------------------
// Tests del fix: el mismo PoC, apuntado a `emision_cuotas`, da vuelta (punto 5)
// ---------------------------------------------------------------------------

test fix_tx1_la_politica_rechaza_emitir_con_donar() {
  !puede_mintear(tx_ataque(), politica_nft_test, nombre_nft_test)
}

test fix_mint_deposito_legitimo_pasa() {
  puede_mintear(tx_deposito(), politica_nft_test, nombre_nft_test)
}

// La politica tambien corre al QUEMAR: el retiro legitimo tiene que seguir andando.
test fix_quema_retiro_legitimo_pasa() {
  puede_mintear(tx_retiro(), politica_nft_test, nombre_nft_test)
}

// Sin la entrada en `tx.redeemers`, no hay nada que asumir: rechaza.
test fix_sin_redeemer_del_fondo_falla() {
  let tx = Transaction { ..tx_deposito(), redeemers: [] }
  !puede_mintear(tx, politica_nft_test, nombre_nft_test)
}

// Sin el NFT del fondo en los inputs: rechaza.
test fix_sin_el_fondo_falla() {
  let tx = Transaction { ..tx_deposito(), inputs: [] }
  !puede_mintear(tx, politica_nft_test, nombre_nft_test)
}

// ---------------------------------------------------------------------------
// Propiedad: recorrer todos los constructores del redeemer (punto 6)
// ---------------------------------------------------------------------------
// "La politica solo deja emitir si el fondo corre con un redeemer que controla
// el mint." Se arma la tx de ataque con CUALQUIER constructor de RedeemerFondo y
// se pide que la politica apruebe si y solo si es Depositar o Retirar.
//
// Contra la version vulnerable la propiedad FALLA: `aiken check` encuentra el
// contraejemplo `Donar`. Por eso ese test va marcado `fail` (pasa si encuentra
// el contraejemplo). Contra el fix, pasa en los 100 casos.

// Generador: cualquiera de los tres constructores, con cualquier monto.
fn redeemer_fondo_cualquiera() -> Fuzzer<RedeemerFondo> {
  fuzz.int_between(0, 2)
    |> fuzz.and_then(
        fn(indice) {
          fuzz.int_at_least(1)
            |> fuzz.map(
                fn(n) {
                  when indice is {
                    0 -> Depositar { monto: n }
                    1 -> Retirar { cuotas: n }
                    _ -> Donar
                  }
                },
              )
        },
      )
}

test prop_vuln_solo_depositar_o_retirar_habilitan_el_mint(
  r via redeemer_fondo_cualquiera(),
) fail {
  let esperado = controla_el_mint(r)
  puede_mintear_vulnerable(tx_ataque_con(r), politica_nft_test, nombre_nft_test) == esperado
}

test prop_fix_solo_depositar_o_retirar_habilitan_el_mint(
  r via redeemer_fondo_cualquiera(),
) {
  let esperado = controla_el_mint(r)
  puede_mintear(tx_ataque_con(r), politica_nft_test, nombre_nft_test) == esperado
}
