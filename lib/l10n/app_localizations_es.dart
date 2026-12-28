// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Spanish Castilian (`es`).
class AppL10nEs extends AppL10n {
  AppL10nEs([String locale = 'es']) : super(locale);

  @override
  String get loginHint => 'Crea tu primera identidad o restaura una existente';

  @override
  String get linkAutoHint =>
      'Los nodos de búsqueda verán la dirección de red del dispositivo.';

  @override
  String get linkManualHint =>
      'Para conectarte por Internet, añade un nodo en la siguiente pantalla.';

  @override
  String get linkSetupTitle => 'Configurar dispositivo';

  @override
  String get loginPattern => 'Patrón';

  @override
  String get loginBio => 'Biometría';

  @override
  String get loginClear => 'Borrar';

  @override
  String get loginShow => 'Mostrar contraseña';

  @override
  String get loginHide => 'Ocultar contraseña';

  @override
  String get loginSetup => 'Crear o restaurar';

  @override
  String get loginSlow => 'El inicio tarda más de lo habitual…';

  @override
  String get loginAuto => 'Buscar la red automáticamente';

  @override
  String get loginOwn => 'Solo mis nodos';

  @override
  String loginStage(int step) {
    return 'Paso $step de 3';
  }

  @override
  String get appName => 'xVeil';

  @override
  String get actionContinue => 'Continuar';

  @override
  String get actionBack => 'Atrás';

  @override
  String get actionCancel => 'Cancelar';

  @override
  String get actionDone => 'Listo';

  @override
  String get actionCopy => 'Copiar';

  @override
  String get actionRemove => 'Quitar';

  @override
  String get preparingTitle => 'Configurando tu nodo';

  @override
  String get preparingBody =>
      'Preparando tu identidad en este dispositivo. Puede tardar un poco: espera, por favor.';

  @override
  String get preparingFirstRunTitle => 'Creando esta identidad';

  @override
  String get preparingFirstRunBody =>
      'Una configuración única: una prueba de trabajo que hace difícil falsificar la identidad. Segundos en un ordenador; en un teléfono, varios minutos o más. Solo ocurre la primera vez: cambiar a ella más adelante es instantáneo.';

  @override
  String get preparingUnlockTitle => 'Abriendo tu contenedor';

  @override
  String get preparingUnlockBody =>
      'Derivando tu clave y descifrando en este dispositivo. Es lento a propósito, para resistir los intentos de adivinar la contraseña. Espera un momento.';

  @override
  String get onboardWelcomeTitle => 'Te damos la bienvenida a xVeil';

  @override
  String get onboardWelcomeBody =>
      'Un mensajero descentralizado y resistente a la censura. Sin número de teléfono. Sin servidor central. Tu identidad y tus mensajes se quedan contigo.';

  @override
  String get onboardCreateIdentity => 'Crear una identidad nueva';

  @override
  String get onboardCreateIdentitySub =>
      'Genera una clave soberana nueva en este dispositivo';

  @override
  String get onboardNoRecoveryPhrase =>
      'Este dispositivo no pudo generar una frase de recuperación, así que no se creó ninguna identidad. Sin ella, una identidad nunca podría restaurarse: inténtelo de nuevo o restaure una identidad existente.';

  @override
  String get onboardRestoreIdentity => 'Restaurar una identidad';

  @override
  String get onboardRestoreIdentitySub =>
      'Con el certificado de recuperación que guardaste para ella';

  @override
  String get onboardRestoreBody =>
      'Elige el archivo del certificado o pega su contenido.';

  @override
  String get onboardLinkDevice => 'Vincular a un dispositivo que ya usas';

  @override
  String get onboardLinkDeviceSub =>
      'Sin frase de recuperación: aprueba este dispositivo desde el que ya tienes';

  @override
  String get onboardLinkDeviceBody =>
      'Este dispositivo recibe una identidad temporal propia para poder llegar a la red. En cuanto lo apruebes desde tu dispositivo actual, se une a tu identidad y la temporal deja de importar. Guarda tu frase de recuperación donde está: aquí no se te pedirá.';

  @override
  String get onboardSetupFailed =>
      'No se pudo crear el contenedor cifrado. Comprueba que haya espacio libre en el dispositivo e inténtalo de nuevo.';

  @override
  String get sshConfirmHostTitle => '¿Es este el servidor correcto?';

  @override
  String sshConfirmHostBody(Object host) {
    return 'Esta es la primera conexión con $host, así que todavía no hay nada con lo que comparar su identidad. Comprueba la huella de abajo con la que muestra el servidor, en el propio servidor y no a través de esta conexión. Si no coinciden, alguien está en medio.';
  }

  @override
  String get sshConfirmHostHint =>
      'Ejecuta esto en el servidor: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub';

  @override
  String get sshConfirmHostAccept => 'Coincide, continuar';

  @override
  String get sshHostNotConfirmed =>
      'Conexión cancelada: no se confirmó la identidad del servidor.';

  @override
  String get storageUnavailableTitle =>
      'El almacenamiento seguro no está disponible';

  @override
  String get storageUnavailableBody =>
      'xVeil no pudo cargar el componente que cifra todo lo que guarda. No se iniciará sin él: continuar significaría una contraseña que no protege nada y datos que desaparecen al cerrar la aplicación.';

  @override
  String get storageUnavailableAction =>
      'Esta versión está dañada o incompleta. Instala xVeil de nuevo desde la página de descargas. Nada de lo que ya estaba guardado en este dispositivo se ha tocado.';

  @override
  String get startupFailedTitle => 'xVeil no pudo iniciarse';

  @override
  String get startupFailedAction =>
      'Cierra xVeil y vuelve a abrirlo. Si el error se repite, adjunta el informe de diagnóstico al pedir ayuda.';

  @override
  String get startupPreferencesBusy =>
      'El archivo de ajustes está en uso. Espera un momento y vuelve a intentarlo.';

  @override
  String get startupPreferencesFormatFailed =>
      'Los ajustes del perfil están dañados o usan un formato incompatible. Se conservó el archivo original.';

  @override
  String get startupPreferencesUnsafeAncestor =>
      'xVeil no pudo abrir los ajustes del perfil porque una carpeta de la ruta no pasó la comprobación de seguridad.';

  @override
  String get startupPreferencesAncestorNotDirectory =>
      'xVeil no pudo abrir los ajustes del perfil porque un elemento de la ruta no es una carpeta.';

  @override
  String get startupPreferencesAncestorOwner =>
      'xVeil no pudo abrir los ajustes del perfil porque el propietario de una carpeta de la ruta no es de confianza.';

  @override
  String get startupPreferencesAncestorPermissions =>
      'xVeil no pudo abrir los ajustes del perfil. Los permisos de una carpeta de la ruta incluyen una autorización de modificación para otra cuenta o grupo.';

  @override
  String startupPreferencesAncestorDepth(int depth) {
    return 'La comprobación falló en el nivel $depth. El nivel 0 es la carpeta donde comenzó la comprobación.';
  }

  @override
  String get startupAclWarningTitle => 'Revisa los permisos de acceso';

  @override
  String get startupAclWarningRisk =>
      'Otras cuentas tienen permisos sobre las carpetas de la lista. Con permisos de escritura o eliminación pueden modificar o reemplazar datos. El acceso a cada archivo también depende de sus propios permisos.';

  @override
  String get startupAclFileWarningRisk =>
      'Otras cuentas pueden acceder a este archivo según los permisos que se muestran a continuación.';

  @override
  String startupAclGrant(String account, String rights) {
    return '$account — $rights';
  }

  @override
  String startupAclOwner(String account) {
    return 'El propietario $account puede cambiar los permisos';
  }

  @override
  String get startupAclEveryone => 'Otros usuarios';

  @override
  String get startupAclDetails => 'Lista de permisos ampliada';

  @override
  String get startupAclRead => 'leer o listar';

  @override
  String get startupAclWrite => 'modificar';

  @override
  String get startupAclExecute => 'ejecutar o atravesar';

  @override
  String get startupAclDelete => 'eliminar o renombrar';

  @override
  String get startupAclDeleteChildren => 'eliminar contenido';

  @override
  String get startupAclChangePermissions => 'cambiar permisos';

  @override
  String get startupAclChangeOwner => 'cambiar propietario';

  @override
  String get startupAclFullControl => 'control total';

  @override
  String get startupAclOther => 'otros permisos';

  @override
  String get startupRuntimeDirectoryFailed =>
      'xVeil necesita una carpeta protegida para los archivos que controlan la conexión. Puedes abrir tus datos locales sin conexión, elegir una carpeta en una unidad local o pedir ayuda a tu administrador.';

  @override
  String get startupRuntimeConsentTitle =>
      'Revisar el acceso a los archivos de control de la red';

  @override
  String get startupRuntimeConsentRisk =>
      'Otras cuentas pueden modificar las carpetas que se muestran abajo. Esto les permite sustituir o alterar los archivos que controlan tu conexión. xVeil puede iniciar el nodo si aceptas este riesgo.';

  @override
  String get startupRuntimeConsentScope =>
      'Tu decisión se aplica a esta ubicación y a los permisos indicados. Es posible que xVeil deje archivos temporales si no puede eliminarlos de forma segura.';

  @override
  String get startupRuntimeConsentOnce => 'Iniciar el nodo hasta reiniciar';

  @override
  String get startupRuntimeConsentRemember =>
      'Iniciar el nodo y recordar mi decisión';

  @override
  String get startupAcceptedAccessTitle => 'Advertencias de acceso aceptadas';

  @override
  String get startupRuntimeChecking =>
      'Comprobando el acceso a las carpetas de control de red…';

  @override
  String get startupRuntimeStillBlocked =>
      'Comprobación terminada. Todavía se necesita una carpeta protegida para conectarse a la red.';

  @override
  String get startupRuntimeOpenOffline => 'Abrir sin conexión';

  @override
  String get startupRuntimeChooseFolder => 'Elegir otra carpeta';

  @override
  String get startupRuntimePickerFailed =>
      'No se pudo abrir el selector de carpetas. Inténtalo de nuevo.';

  @override
  String get startupRuntimeInvalidPath =>
      'Esta ruta no corresponde a una carpeta local compatible.';

  @override
  String get startupRuntimeUnsafeAncestor =>
      'El propietario o los permisos permiten a otra cuenta modificar esta carpeta o su contenido.';

  @override
  String get startupRuntimeInsufficientPrivacy =>
      'xVeil necesita una carpeta privada que pertenezca a tu cuenta.';

  @override
  String get startupRuntimeNameExhausted =>
      'Todos los nombres de carpetas temporales están ocupados. Elige otra carpeta o vuelve a intentarlo más tarde.';

  @override
  String get startupRuntimeCannotWrite =>
      'xVeil no pudo crear su subcarpeta privada ni escribir en ella. Comprueba los permisos de escritura y el espacio disponible en el disco.';

  @override
  String get startupRuntimeCannotVerify =>
      'Windows no proporcionó la información necesaria para verificar el acceso a la carpeta.';

  @override
  String get preferencesStagingAccessRefused =>
      'xVeil no pudo verificar el acceso privado al archivo temporal o de bloqueo. Revisa los permisos heredados de la carpeta e intenta guardar otra vez.';

  @override
  String get preferencesAccessPolicyNotPreserved =>
      'xVeil no pudo guardar los ajustes conservando el propietario o los permisos del archivo. Revisa los permisos o consulta a tu administrador.';

  @override
  String get profileAclContinueOnce => 'Continuar una vez';

  @override
  String get profileAclRememberChoice => 'Continuar y recordar mi elección';

  @override
  String get profileAclResetTitle =>
      'Borrar las decisiones guardadas sobre permisos';

  @override
  String get profileAclResetHint =>
      'Se aplica a todos los perfiles de xVeil de esta cuenta del sistema.';

  @override
  String get profileAclResetConfirm =>
      '¿Borrar las decisiones de todos los perfiles de esta cuenta? xVeil volverá a comprobar los permisos después de reiniciar.';

  @override
  String get profileAclResetDone =>
      'Decisiones sobre permisos eliminadas. Reinicia xVeil para comprobarlos de nuevo.';

  @override
  String get profileAclResetFailed =>
      'xVeil no pudo borrar todas las decisiones. Comprueba el acceso al almacenamiento seguro de tu cuenta.';

  @override
  String get startupAclCorrectionHint =>
      'Revisa el acceso en las propiedades de los archivos o carpetas o consulta al administrador del sistema. Tu elección se aplica a cada elemento de la lista y a sus permisos actuales.';

  @override
  String get startupAclInvalidPath =>
      'La ruta del perfil no es válida o está fuera de una unidad local. Comprueba la ubicación configurada.';

  @override
  String get startupAclAccessDenied =>
      'El sistema operativo denegó el acceso a una parte de la ruta del perfil. Comprueba los permisos de tu cuenta o consulta con tu administrador.';

  @override
  String get startupAclLinkedPath =>
      'La ruta del perfil pasa por un enlace o punto de unión de Windows. Comprueba la ubicación del perfil.';

  @override
  String get startupAclExpectedFolder =>
      'Un elemento ocupa el lugar donde xVeil espera una carpeta. Comprueba la ubicación del perfil.';

  @override
  String get startupAclExpectedFile =>
      'Una carpeta ocupa el lugar del archivo de ajustes. Comprueba la ubicación del perfil.';

  @override
  String get startupAclInsufficientPrivacy =>
      'xVeil no pudo verificar el propietario o los permisos necesarios del perfil. Revísalos en los ajustes del sistema o consulta con tu administrador.';

  @override
  String get startupAclPathChanged =>
      'Un archivo o carpeta cambió durante la apertura. Cierra otras aplicaciones que usen el perfil y vuelve a abrir xVeil.';

  @override
  String get startupAclFilesystemUnavailable =>
      'xVeil no pudo abrir o leer parte de la ruta. Comprueba la disponibilidad de la unidad y el acceso de tu cuenta.';

  @override
  String get startupAclLockInvalid =>
      'El archivo de bloqueo del perfil no es válido. Cierra otras instancias de xVeil. Si persiste el problema, copia un informe para tu administrador.';

  @override
  String get startupAclStorageRoleUnavailable =>
      'xVeil no pudo abrir los registros del almacenamiento del perfil. Comprueba la unidad y copia un informe si persiste el problema.';

  @override
  String get startupProfileChoiceUnreadable =>
      'xVeil no pudo leer el perfil guardado. Comprueba la unidad y el acceso de tu cuenta, y vuelve a abrir xVeil.';

  @override
  String get startupProfileChoiceInvalid =>
      'El nombre del perfil guardado no es válido. Selecciona un perfil existente al iniciar o pide a tu administrador que corrija la elección guardada.';

  @override
  String get startupAclApprovalFailed =>
      'No se pudo guardar tu elección. Puedes volver a intentarlo o cerrar xVeil.';

  @override
  String get startupAclClose => 'No iniciar';

  @override
  String get startupAclContinueOnce => 'Iniciar y permitir hasta reiniciar';

  @override
  String get startupAclRemember => 'Iniciar y recordar mi elección';

  @override
  String get startupAclRecheck => 'Comprobar los permisos de nuevo';

  @override
  String get startupRetry => 'Reintentar';

  @override
  String get storageTitle => '¿Cómo quieres guardar tus datos?';

  @override
  String get storageHiddenTitle => 'Espacio oculto';

  @override
  String get storageHiddenBody =>
      'Tus chats y tus claves viven en un contenedor cifrado con negación plausible. Un adversario que se apodere de tu dispositivo no puede demostrar siquiera que los datos existen.';

  @override
  String get storagePlainTitle => 'Almacenamiento normal';

  @override
  String get storagePlainBody =>
      'Más rápido de configurar, pero la existencia de tus datos queda a la vista de cualquiera que inspeccione el dispositivo.';

  @override
  String get storagePlainWarning =>
      'No recomendado para personas en riesgo alto. Elige esto solo si la negación plausible no te preocupa.';

  @override
  String get lockPasswordHint => 'Introduce tu contraseña';

  @override
  String get lockUnlock => 'Desbloquear';

  @override
  String get lockWrong => 'Contraseña incorrecta';

  @override
  String get lockStorageBusy =>
      'El almacenamiento está ocupado. Vuelve a intentarlo. Si persiste, cierra xVeil por completo y ábrelo de nuevo.';

  @override
  String get lockStorageOpenFailed =>
      'No se pudo abrir el almacenamiento. Vuelve a intentarlo. Si persiste, guarda un informe de diagnóstico.';

  @override
  String get lockTeardownIncomplete =>
      'El bloqueo no se completó: un nodo o túnel VPN puede seguir activo hasta cerrar la app por completo. Ciérrala y vuelve a abrirla para asegurarte.';

  @override
  String get lockNotificationClearIncomplete =>
      'Puede que algunas notificaciones del sistema sigan visibles. Puedes descartar manualmente las notificaciones de xVeil que queden.';

  @override
  String get lockWipe => 'Borrar todos los datos';

  @override
  String get lockWipeBody =>
      'Esto elimina de forma permanente el contenedor y TODAS las identidades que hay dentro, incluidas las ocultas o señuelo. No se puede deshacer: sin el contenedor los datos son irrecuperables, incluso con la contraseña correcta.';

  @override
  String get profileWipeBody =>
      'Se eliminarán permanentemente todas las identidades de este perfil, con almacenamiento oculto, cifrado o sin cifrar, junto con sus datos, ajustes, acceso rápido y modelos descargados. Se conservarán los demás perfiles y las carpetas externas.';

  @override
  String get lockWipeTypePrompt =>
      'Para confirmar el borrado permanente, escribe esta frase exactamente:';

  @override
  String get lockWipePhrase => 'Entiendo las consecuencias';

  @override
  String get lockWipeConfirm => 'Borrar para siempre';

  @override
  String get lockWipeLeftTitle =>
      'Parte de los datos sigue en este dispositivo';

  @override
  String get lockWipeLeftContainer =>
      'No se ha podido borrar el contenedor y sigue en este dispositivo.';

  @override
  String get lockWipeLeftFiles =>
      'No se han podido borrar los archivos grandes guardados junto al contenedor y siguen en este dispositivo.';

  @override
  String get lockWipeLeftBoth =>
      'No se han podido borrar ni el contenedor ni los archivos grandes guardados junto a él, y ambos siguen en este dispositivo.';

  @override
  String get lockWipeLeftSpeechModel =>
      'No se ha podido borrar el modelo de voz descargado y sigue en este dispositivo.';

  @override
  String get lockWipeLeftRewrite =>
      'No se pudieron borrar las copias temporales del contenedor.';

  @override
  String get lockWipeLeftRewriteUnknown =>
      'No se pudo comprobar si quedan copias temporales del contenedor.';

  @override
  String get lockWipeLeftSpeechModelUnknown =>
      'No se pudo comprobar el modelo de voz: este dispositivo no indicó dónde se guarda.';

  @override
  String get lockWipeLeftTranslationsUnknown =>
      'No se pudieron comprobar los modelos de traducción: este dispositivo no indicó dónde se guardan.';

  @override
  String get lockWipeLeftNetwork =>
      'La parte de red no confirmó su parada: el túnel o el nodo podrían seguir activos hasta que se cierre la aplicación.';

  @override
  String get lockWipeLeftTranslations =>
      'No se han podido borrar los idiomas de traducción descargados, y sus nombres siguen en este dispositivo.';

  @override
  String get lockWipeLeftRest =>
      'Todo lo demás se ha destruido. Vuelve a intentarlo; si sigue sin conseguirlo, es que algo más de este equipo lo está reteniendo, como una herramienta de copias de seguridad o un disco de solo lectura.';

  @override
  String get lockWipeMissingPlan =>
      'xVeil no encontró el plan de eliminación y no puede reanudar este intento. Puede que queden datos en el dispositivo. Cierra xVeil por completo y vuelve a abrirlo. Si el perfil está disponible, revísalo y confirma de nuevo la eliminación.';

  @override
  String get lockWipeStopped =>
      'El borrado se ha interrumpido a medias, así que parte de tus datos puede seguir en este dispositivo. Vuelve a intentarlo.';

  @override
  String get lockWipeRetry => 'Volver a intentarlo';

  @override
  String get navChats => 'Chats';

  @override
  String get navCommunities => 'Comunidades';

  @override
  String get navFeed => 'Novedades';

  @override
  String get navNetwork => 'Red';

  @override
  String get navHelp => 'Ayuda';

  @override
  String get helpIntro =>
      'Respuestas breves a las preguntas que plantea esta aplicación. No hace falta ningún conocimiento técnico.';

  @override
  String get helpWhatTitle => '¿Qué es esto?';

  @override
  String get helpWhatBody =>
      'Un mensajero sin ninguna empresa detrás. No hay servidor que guarde tus mensajes, no hay cuenta, y nadie te pidió el teléfono ni el correo: no hay adónde enviarlos.\n\nTus mensajes van directos a la persona a la que escribes, o los reenvían copias de esta misma aplicación en otros dispositivos hasta que llegan. Se cierran en tu dispositivo y se abren en el suyo, y nadie por el camino puede leerlos.\n\nDe ahí una consecuencia que conviene saber desde el principio: como nadie guarda nada por ti, nadie puede devolvértelo. Existe lo que está en tus dispositivos.';

  @override
  String get helpIdentityTitle => '¿Quién soy aquí?';

  @override
  String get helpIdentityBody =>
      'Al abrir la aplicación por primera vez se creó una identidad: una cadena larga de caracteres que es tu dirección en esta red. Puedes darle un nombre para ti; los demás ven el nombre que ellos te pusieron.\n\nTambién elegiste una contraseña. No abre una cuenta en algún sitio: abre el almacenamiento de ESTE dispositivo. Nadie puede restablecerla, porque nadie más la tiene.\n\nSi te ofrecieron una frase de recuperación, escríbela en papel y guárdala bien. Es la única forma de volver a ser la misma persona en un dispositivo nuevo.';

  @override
  String get helpContactsTitle => '¿Cómo añado a alguien?';

  @override
  String get helpContactsBody =>
      'Menú → Añadir contacto. Obtienes un enlace (y un código QR). Envíaselo como quieras: por otro mensajero, una foto de la pantalla, una nota en papel.\n\nCuando lo abra, podrá escribirte. Verás la solicitud y decidirás si la aceptas.\n\nUn enlace es una invitación, no un número de teléfono: puedes crear uno nuevo cuando quieras, y uno antiguo sin usar no hace ningún daño.';

  @override
  String get helpOfflineTitle => 'Dice sin conexión, o no llega nada';

  @override
  String get helpOfflineBody =>
      'La aplicación necesita al menos otro nodo para alcanzar el resto de la red. Si no encuentra ninguno, aparece una franja gris arriba y tus mensajes esperan: no se pierden y salen en cuanto haya una ruta.\n\nLas razones habituales:\n\n• Estás en una red que bloquea mucho: wifi de hotel o de oficina. Los datos móviles suelen funcionar.\n• El teléfono durmió la aplicación. Ábrela y dale un momento.\n• Desactivaste los nodos de entrada compartidos y no añadiste ninguno propio. Entonces la franja lo dice en rojo, y se vuelven a activar en Red.\n\nLa otra persona también tiene que ser alcanzable en algún momento. Un mensaje a alguien con el teléfono apagado le espera.';

  @override
  String get helpCallsTitle => 'Llamadas';

  @override
  String get helpCallsBody =>
      'Voz y vídeo, en la misma ventana que el chat. Ambos tenéis que estar en línea a la vez: no hay nada en medio que guarde una llamada para después.\n\nUna llamada que nadie contestó deja una línea en la conversación, para que se vea que alguien lo intentó.\n\nSi una llamada no conecta, casi siempre es por lo mismo que cuando no llegan los mensajes: ahora no hay ruta hasta la otra parte.';

  @override
  String get helpFilesTitle => 'Archivos y carpetas compartidas';

  @override
  String get helpFilesBody =>
      'Puedes enviar un archivo en un chat como un mensaje. Los grandes viajan por partes y continúan donde se quedaron, así que perder la conexión no es perder el archivo.\n\nUna carpeta compartida es una carpeta de TU dispositivo que dejas leer a ciertas personas. No hay ninguna nube detrás: mientras tu dispositivo esté apagado, nadie puede sacar nada de ella.\n\nUn enlace a una carpeta se puede retirar. Después deja de funcionar, incluso para quien lo hubiera guardado.';

  @override
  String get helpIdentitiesTitle => 'Varias identidades, varios dispositivos';

  @override
  String get helpIdentitiesBody =>
      'Puedes tener más de una identidad: nombres, contactos y almacenamiento separados. No saben nada la una de la otra, y desde fuera no se puede saber que son de la misma persona.\n\nTambién puedes vincular un segundo dispositivo a la misma identidad: un teléfono y un ordenador, por ejemplo. Se pasan los mensajes para que ambos estén al día.\n\nCambiar de identidad lo cambia todo a la vez: chats, archivos, ajustes. Si dudas desde cuál escribes, mira el nombre de arriba.';

  @override
  String get helpPrivacyTitle =>
      'Qué hacen de verdad los ajustes de privacidad';

  @override
  String get helpPrivacyBody =>
      'El enrutado anónimo manda tu tráfico por varios nodos ajenos, de modo que ni la otra persona ni quien observe aprenden tu dirección. Es más lento. Cuando está activo hay una franja arriba.\n\nLa conexión directa (P2P) es el intercambio contrario: rápida, y la otra parte aprende tu dirección. Se ajusta por contacto y por identidad.\n\nLos mensajes que desaparecen se borran en ambos lados pasado el tiempo que fijes. Es una comodidad, no una garantía: quien quiera conservar lo que enviaste siempre puede fotografiar la pantalla.';

  @override
  String get helpLossTitle =>
      'Si pierdes el dispositivo u olvidas la contraseña';

  @override
  String get helpLossBody =>
      'No hay recuperación. Ni por nuestra parte ni por la de nadie: la contraseña no se guarda en ningún sitio y no hay cuenta que restablecer.\n\nLo que protege es la preparación: escribe la frase de recuperación en papel y vincula un segundo dispositivo mientras puedas. El segundo dispositivo lleva la misma identidad, así que perder uno es una molestia y no un final.\n\nEs el precio de aquello que hace útil a esta aplicación: si pudiéramos devolverte tus mensajes, también podríamos dárselos a otro.';

  @override
  String get helpStuckTitle => 'Algo no funciona';

  @override
  String get helpStuckBody =>
      'Empieza por Red. Ahí se dice con palabras si el nodo está en marcha, con cuántos nodos estás conectado y qué falla, si falla algo.\n\nSi hay cero nodos, mira la franja de arriba: dice si no se encontró a nadie o si la entrada a la red está desactivada.\n\nSi un mensaje no sale, está esperando, no perdido. Saldrá en cuanto haya una ruta.';

  @override
  String get helpGoNetwork =>
      'Si el nodo está en marcha y con quién estás conectado';

  @override
  String get helpGoSettings =>
      'Contraseñas, privacidad, notificaciones y apariencia';

  @override
  String get navSettings => 'Ajustes';

  @override
  String get navCalls => 'Llamadas';

  @override
  String get callLogEmpty => 'Todavía no hay llamadas';

  @override
  String get callLogLoadFailed => 'No se pudo cargar el historial de llamadas';

  @override
  String get callLogEmptyHint =>
      'Las llamadas que hagas y recibas en cualquiera de tus dispositivos aparecerán aquí';

  @override
  String get callOutcomeMissed => 'Perdida';

  @override
  String get callKindVoice => 'Llamada de voz';

  @override
  String get callKindVideo => 'Videollamada';

  @override
  String get callOutcomeCompleted => 'Llamada,';

  @override
  String get callOutcomeAnsweredElsewhere => 'Respondida en otro dispositivo';

  @override
  String get callOutcomeDeclined => 'Rechazada';

  @override
  String get callOutcomeCancelled => 'Cancelada';

  @override
  String get callOutcomeBusy => 'Ocupado';

  @override
  String get callOutcomeFailed => 'Fallida';

  @override
  String get spaceCreateTitle => 'Nueva comunidad';

  @override
  String get spaceCreateAction => 'Crear';

  @override
  String get spaceNameHint => 'Nombre de la comunidad';

  @override
  String get spaceDescriptionLabel => 'Descripción';

  @override
  String get spaceDescriptionHint => 'Para qué es esta comunidad';

  @override
  String get spaceDescriptionEditTitle => 'Editar descripción';

  @override
  String get spaceProfileMediaTitle => 'Imágenes de la comunidad';

  @override
  String get spaceProfileMediaEmpty => 'Todavía no hay avatar ni portada';

  @override
  String get spaceProfileMediaSet =>
      'El avatar y la portada se comparten con los miembros';

  @override
  String get spaceAvatarChange => 'Cambiar avatar';

  @override
  String get spaceCoverChange => 'Cambiar portada';

  @override
  String get spaceProfileMediaClear => 'Quitar imágenes';

  @override
  String get spaceDescriptionSave => 'Guardar descripción';

  @override
  String get spaceVisibilityLabel => 'Visibilidad';

  @override
  String get spaceVisibilityPublic => 'Pública';

  @override
  String get spaceVisibilityPrivate => 'Privada';

  @override
  String get spaceVisibilitySecret => 'Secreta';

  @override
  String get spaceVisibilityPublicHint =>
      'Las publicaciones pueden compartirse públicamente.';

  @override
  String get spaceSearchListing => 'Mostrar en la búsqueda pública';

  @override
  String get spaceSearchConsent =>
      'Otros nodos podrán compartir el perfil, las publicaciones públicas y un enlace para unirse sin aprobación. Esta opción no se puede cambiar después de crear la comunidad.';

  @override
  String get spaceActionAppointed => 'Designó un sucesor';

  @override
  String get spaceActionRevoked => 'Revocó la designación';

  @override
  String get spaceActionApproved => 'Aprobó la sucesión';

  @override
  String get spaceContinuity => 'Continuidad de la comunidad';

  @override
  String get spaceSuccessionHint =>
      'Ambas personas de confianza deben aprobar antes de que el sucesor asuma el control. Pueden hacerlo aunque el propietario esté en línea. La prueba pública incluye los identificadores de los firmantes y referencias al registro de control.';

  @override
  String get spaceSuccessor => 'Sucesor';

  @override
  String get spaceWitness => 'Persona de confianza';

  @override
  String get spaceAppoint => 'Designar sucesor';

  @override
  String get spaceCancelPlan => 'Revocar designación';

  @override
  String get spaceApprovePlan => 'Aprobar transferencia';

  @override
  String get spaceClaimPlan => 'Asumir el control';

  @override
  String get spaceFork => 'Crear continuación';

  @override
  String get spaceForkHint =>
      'Se creará una comunidad privada separada con un enlace al original. Los miembros, mensajes y archivos permanecerán en el original.';

  @override
  String get spaceOrigin => 'Comunidad original';

  @override
  String get spacePlanMissing =>
      'Sin sucesor. El propietario necesita otros tres miembros para designarlo.';

  @override
  String get spaceChannelList => 'Mostrar el canal en la búsqueda';

  @override
  String get spaceChannelUnlist => 'Quitar el canal de la búsqueda';

  @override
  String get spaceChannelListHint =>
      'Cualquiera podrá encontrar la comunidad por el nombre del canal. Suscriptores y miembros podrán compartir hasta 8 nombres firmados. Solo los miembros podrán leer los mensajes.';

  @override
  String get spaceChannelUnlistHint =>
      'Este dispositivo publicará la retirada. Otros nodos pueden seguir compartiendo el anuncio anterior hasta siete días.';

  @override
  String get spaceChannelListingFailed =>
      'Canal creado. No se pudo guardar la opción de búsqueda. Comprueba el nombre y el límite de 8 canales.';

  @override
  String get spaceChannelListed =>
      'El nombre aparecerá cuando se distribuya el anuncio.';

  @override
  String get spaceChannelUnlisted => 'Se dejó de publicar el nombre.';

  @override
  String spaceChannelMatches(String names) {
    return 'Canales encontrados — $names. Únete a la comunidad para leerlos.';
  }

  @override
  String get spaceSingleSource =>
      'Una fuente. El contenido puede no estar disponible si se desconecta.';

  @override
  String get spaceSearchEnabled =>
      'Búsqueda activada. Usa el menú de cada canal para publicar su nombre.';

  @override
  String get spaceSearchDisabled =>
      'Búsqueda desactivada al crear la comunidad. Comparte un enlace o una invitación.';

  @override
  String get spaceVisibilityPrivateHint =>
      'Se entra por invitación y el contenido de la comunidad se cifra para los miembros actuales.';

  @override
  String get spaceVisibilitySecretHint =>
      'Las invitaciones ocultan el nombre de la comunidad; el contenido se cifra y la comunidad nunca aparece en las búsquedas.';

  @override
  String get spaceEmpty => 'Todavía no hay comunidades';

  @override
  String get spaceOperationFailed =>
      'No se pudo actualizar la comunidad. Comprueba la red e inténtalo de nuevo.';

  @override
  String get spaceChannelsEmpty => 'No hay canales en esta comunidad';

  @override
  String get spaceChannelCreateTitle => 'Nuevo canal';

  @override
  String get spaceChannelNameHint => 'Nombre del canal';

  @override
  String get spaceChannelDescriptionHint => 'Descripción (opcional)';

  @override
  String get spaceChannelKind => 'Tipo de canal';

  @override
  String get spaceChannelText => 'Canal de texto';

  @override
  String get spaceChannelVoice => 'Canal de voz';

  @override
  String get spaceChannelCategory => 'Categoría';

  @override
  String get spaceChannelCategoryLabel => 'Colocar en la categoría';

  @override
  String get spaceChannelNoCategory => 'Raíz de la comunidad';

  @override
  String get spaceChannelAccess => 'Acceso';

  @override
  String get spaceChannelAccessSpace => 'Todos los miembros de la comunidad';

  @override
  String get spaceChannelAccessRestricted =>
      'Restringido · al principio solo administradores';

  @override
  String get spaceChannelAccessSecret =>
      'Secreto · al principio solo administradores; TODAVÍA no está oculto: la protección es la misma que la de Restringido';

  @override
  String get spaceChannelHistory => 'Historial para los nuevos miembros';

  @override
  String get spaceChannelHistoryFromJoin => 'Solo desde que se unen';

  @override
  String get spaceChannelHistoryFull => 'Todo el historial del canal';

  @override
  String get spaceChannelHistorySinceNow => 'Los mensajes a partir de ahora';

  @override
  String get spaceChannelManage => 'Gestionar canal';

  @override
  String get spaceChannelEdit => 'Editar canal';

  @override
  String get spaceChannelSave => 'Guardar canal';

  @override
  String get spaceChannelArchive => 'Archivar canal';

  @override
  String get spaceChannelRestore => 'Restaurar canal';

  @override
  String get spaceChannelMakeDefault => 'Hacer canal predeterminado';

  @override
  String get spaceChannelArchived => 'Archivado';

  @override
  String get spaceChannelArchiveCategoryBlocked =>
      'Primero mueve o archiva los canales activos de esta categoría.';

  @override
  String get spaceVoiceStartFailed =>
      'No se pudo iniciar esta sesión de voz ni unirse a ella.';

  @override
  String get spacePostsTitle => 'Publicaciones';

  @override
  String get spacePostsEmpty => 'Todavía no hay publicaciones';

  @override
  String get spacePostCreateTitle => 'Nueva publicación';

  @override
  String get spacePostTitleHint => 'Título (opcional)';

  @override
  String get spacePostBodyHint => 'Comparte una novedad con la comunidad…';

  @override
  String get spacePostBlocks => 'Bloques';

  @override
  String get spacePostBlockParagraph => 'Párrafo';

  @override
  String get spacePostBlockHeading1 => 'Título grande';

  @override
  String get spacePostBlockHeading2 => 'Título mediano';

  @override
  String get spacePostBlockHeading3 => 'Título pequeño';

  @override
  String get spacePostBlockBulletList => 'Lista con viñetas';

  @override
  String get spacePostBlockOrderedList => 'Lista numerada';

  @override
  String get spacePostBlockCode => 'Bloque de código';

  @override
  String get spacePostBlockDivider => 'Separador';

  @override
  String get spacePostPreview => 'Vista previa de la publicación';

  @override
  String get spacePostContinueEditing => 'Seguir editando';

  @override
  String get spacePostPublish => 'Publicar';

  @override
  String get spacePostDraftHint =>
      'Guardado cifrado en este dispositivo. El borrador no se comparte hasta que lo publiques.';

  @override
  String get spacePostDraftWriteFailed =>
      'No se pudo guardar el borrador en este dispositivo. Inténtalo de nuevo.';

  @override
  String get spacePostSubmitFailed =>
      'No se pudo guardar la publicación. Puedes volver a intentarlo en este editor.';

  @override
  String get spacePostDraftCleanupFailed =>
      'La publicación se guardó, pero no se pudo eliminar su borrador local.';

  @override
  String get spacePostSchedule => 'Programar';

  @override
  String get spacePostScheduleClear => 'Publicar de inmediato';

  @override
  String get spacePostScheduleFuture => 'Elige un momento en el futuro.';

  @override
  String get spacePostScheduleDeviceHint =>
      'Cifrado en este dispositivo y no se comparte antes de la publicación. Si xVeil está cerrado o bloqueado a esa hora, se publicará tras el siguiente desbloqueo.';

  @override
  String get spacePostScheduledSuccess => 'Publicación programada';

  @override
  String get spacePostScheduledPublications => 'Publicaciones programadas';

  @override
  String get spacePostScheduledFailed =>
      'No se publicó. Revísala y reinténtalo o cancélala.';

  @override
  String get spacePostScheduledReadFailed =>
      'No se pudieron cargar las publicaciones programadas.';

  @override
  String get spacePostPublishNow => 'Publicar ahora';

  @override
  String get spacePostPublishedNow => 'Publicación publicada';

  @override
  String get spacePostCancelSchedule => 'Cancelar programación';

  @override
  String get spacePostCancelScheduleTitle =>
      '¿Cancelar la publicación programada?';

  @override
  String get spacePostCancelScheduleBody =>
      'Se eliminará la copia local cifrada de esta publicación programada.';

  @override
  String get spacePostScheduleCancelled => 'Publicación programada cancelada';

  @override
  String get spacePostMediaAttach => 'Añadir contenido o archivo';

  @override
  String get spacePostMediaRejected =>
      'No se pudieron adjuntar algunos archivos';

  @override
  String get spacePostRecordVoice => 'Grabar mensaje de voz';

  @override
  String get spacePostRecordShortVideo => 'Grabar vídeo corto';

  @override
  String get spacePostUseRecording => 'Usar la grabación';

  @override
  String get spacePostEdit => 'Editar publicación';

  @override
  String get spacePostEdited => 'Editada';

  @override
  String get spacePostPin => 'Fijar';

  @override
  String get spacePostUnpin => 'Dejar de fijar';

  @override
  String get spacePostPinned => 'Fijada';

  @override
  String get spacePostCommentsTitle => 'Comentarios';

  @override
  String get spacePostCommentsOpen => 'Abrir comentarios';

  @override
  String get spacePostCommentsEmpty => 'Todavía no hay comentarios';

  @override
  String get spacePostCommentsEmptyHint =>
      'Empieza un debate sobre esta publicación.';

  @override
  String spacePostCommentsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count comentarios',
      one: '1 comentario',
      zero: 'Sin comentarios',
    );
    return '$_temp0';
  }

  @override
  String get spacePostCommentHint => 'Escribe un comentario…';

  @override
  String get spacePostCommentSend => 'Enviar comentario';

  @override
  String get spacePostCommentReply => 'Responder';

  @override
  String get spacePostCommentEdit => 'Editar';

  @override
  String get spacePostCommentEditing => 'Editando el comentario';

  @override
  String get spacePostCommentCancelEdit => 'Cancelar la edición';

  @override
  String get spacePostCommentSaveEdit => 'Guardar cambios';

  @override
  String get spacePostCommentEdited => 'editado';

  @override
  String get spacePostCommentEditFailed =>
      'No se pudieron guardar los cambios del comentario';

  @override
  String get spacePostCommentDelete => 'Eliminar';

  @override
  String get spacePostCommentDeleteTitle => '¿Eliminar el comentario?';

  @override
  String get spacePostCommentDeleteBody =>
      'El comentario desaparecerá para los miembros y, si era público, también del canal público. Esto no se puede deshacer.';

  @override
  String get spaceModerationDeleteComment => 'Retirar comentario';

  @override
  String get spacePostCommentBlockAuthor => 'Bloquear al autor';

  @override
  String get spacePostCommentBlockAuthorTitle => '¿Bloquear a este autor?';

  @override
  String get spacePostCommentBlockAuthorBody =>
      'Sus publicaciones, comentarios, menciones y mensajes directos quedarán ocultos en esta identidad. No se le avisará.';

  @override
  String get spacePostCommentParentUnavailable =>
      'El comentario original se eliminó o está oculto';

  @override
  String spacePostCommentReplyingTo(String author) {
    return 'Respondiendo a $author';
  }

  @override
  String get spacePostCommentCancelReply => 'Cancelar la respuesta';

  @override
  String get spacePostCommentFailed => 'No se pudo publicar este comentario';

  @override
  String get spacePostCommentTooLong =>
      'El comentario es demasiado grande para cifrarlo y enviarlo.';

  @override
  String get spacePostCommentReadOnly => 'Este debate es de solo lectura.';

  @override
  String get spacePostCommentPublic => 'Visible en el canal público';

  @override
  String get spacePostCommentPublicHint =>
      'Crea una copia pública aparte, firmada por su autor. Quien no sea miembro podrá leerla.';

  @override
  String get spacePostPublicReaction => 'Añadir una reacción pública';

  @override
  String get spacePostPublicDiscussionReadOnly =>
      'Solo se muestran los comentarios y las reacciones que sus autores hicieron públicos de forma explícita.';

  @override
  String get feedPinnedTitle => 'Fijado';

  @override
  String get feedRecentTitle => 'Reciente';

  @override
  String get spacePostDelete => 'Eliminar publicación';

  @override
  String get spacePostDeleteTitle => '¿Eliminar esta publicación?';

  @override
  String get spacePostDeleteBody =>
      'Una lápida firmada la retirará del canal de la comunidad en todos los dispositivos sincronizados de los miembros. Esto no se puede deshacer.';

  @override
  String get spacePostTypePost => 'Publicación';

  @override
  String get spacePostTypeArticle => 'Artículo';

  @override
  String get spacePostTypeVideo => 'Vídeo';

  @override
  String get spacePostTypeShortVideo => 'Vídeo corto';

  @override
  String get spacePostTypeAudio => 'Audio';

  @override
  String get spacePostTypeVoiceMessage => 'Mensaje de voz';

  @override
  String get spaceFeedEnable => 'Mostrar esta comunidad en Novedades';

  @override
  String get spaceFeedDisable => 'Ocultar esta comunidad de Novedades';

  @override
  String get spaceSubscriptionSettings => 'Novedades y notificaciones';

  @override
  String get spaceFeedSetting => 'Publicaciones en Novedades';

  @override
  String get spaceFeedSettingHint =>
      'Esto cambia solo tus Novedades combinadas; sigues siendo miembro de la comunidad.';

  @override
  String get spaceNotificationsSetting => 'Notificaciones de publicaciones';

  @override
  String get spaceNotificationsSettingHint =>
      'Avisar en este dispositivo cuando llegue una publicación nueva de la comunidad.';

  @override
  String get spacePublicReadOnly => 'Suscripción pública · solo lectura';

  @override
  String get spacePublicSnapshotStale =>
      'Se muestra la última instantánea verificada. Para actualizarla hace falta un portador verificado accesible.';

  @override
  String get spacePublicUnsubscribe => 'Cancelar la suscripción';

  @override
  String get spacePublicUnsubscribeConfirm =>
      '¿Quitar de este dispositivo esta suscripción pública y su instantánea sin conexión?';

  @override
  String get spaceDiscoveryAction => 'Buscar comunidades públicas';

  @override
  String get spaceDiscoveryTitle => 'Buscar comunidades públicas';

  @override
  String get spaceDiscoveryHint =>
      'Nombre de comunidad o canal, o node_id exacto';

  @override
  String get spaceDiscoveryIdle =>
      'Escribe dos o más caracteres del nombre de la comunidad o del canal, o el node_id exacto de la comunidad.';

  @override
  String get spaceDiscoverySearching =>
      'Buscando comunidades públicas verificadas';

  @override
  String spaceDiscoveryResults(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count comunidades verificadas',
      one: '1 comunidad verificada',
    );
    return '$_temp0';
  }

  @override
  String get spaceDiscoveryNoVerifiedResults =>
      'No se encontraron anuncios públicos coincidentes.';

  @override
  String get spaceDiscoveryUnavailable =>
      'La búsqueda pública no está disponible. Comprueba la conexión e inténtalo de nuevo.';

  @override
  String get spaceDiscoveryPartialQuorum =>
      'Se encontró un anuncio que coincide, pero todavía no tiene suficientes portadores verificados independientes.';

  @override
  String spaceDiscoveryPosts(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count publicaciones',
      one: '1 publicación',
      zero: 'Sin publicaciones',
    );
    return '$_temp0';
  }

  @override
  String spaceDiscoverySources(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count fuentes verificadas',
      one: '1 fuente verificada',
    );
    return '$_temp0';
  }

  @override
  String get spacePublicSubscribe => 'Suscribirse';

  @override
  String get spaceCommentNotificationsSetting => 'Notificaciones de debates';

  @override
  String get spaceCommentNotificationsSettingHint =>
      'Elige qué comentarios nuevos avisan en este dispositivo.';

  @override
  String get spaceCommentNotificationsAll => 'Todos los comentarios';

  @override
  String get spaceCommentNotificationsReplies =>
      'Las respuestas a mí y los comentarios en mis publicaciones';

  @override
  String get spaceCommentNotificationsNone => 'Desactivadas';

  @override
  String get spaceHideRecommendationsSetting =>
      'No recomendarme esta comunidad';

  @override
  String get spaceHideRecommendationsSettingHint =>
      'Mantener esta comunidad fuera de las recomendaciones en este dispositivo.';

  @override
  String get spaceSettingsTitle => 'Miembros y ajustes';

  @override
  String get spaceMembersTooltip => 'Miembros y ajustes';

  @override
  String get spaceChannelRotateKey => 'Cambiar la clave';

  @override
  String get spaceChannelRotateKeyHint =>
      'Los mismos miembros, una clave nueva a partir de ahora';

  @override
  String get spaceChannelRotateKeyDone => 'El canal tiene una clave nueva';

  @override
  String get spaceRetentionTitle => 'Conservación del historial';

  @override
  String get spaceRetentionSafetyHint =>
      'La política de la comunidad y el historial local de este dispositivo son independientes.';

  @override
  String get spaceRetentionGlobal => 'Política de la comunidad';

  @override
  String get spaceRetentionGlobalHint =>
      'Firmada por la propietaria y aplicada por todos los miembros.';

  @override
  String get spaceRetentionLocal => 'En este dispositivo';

  @override
  String get spaceRetentionLocalHint =>
      'Solo oculta el historial local; nunca borra contenido para los demás miembros.';

  @override
  String get spaceRetentionMediaOnly => 'Eliminar solo el contenido multimedia';

  @override
  String get spaceRetentionMediaOnlyHint =>
      'Conserva el texto de los mensajes y las publicaciones, y caduca los adjuntos pasado el periodo elegido.';

  @override
  String get spaceRetentionMediaExpired =>
      'Contenido multimedia retirado por la política de conservación';

  @override
  String get spaceActiveTitle => 'La comunidad está activa';

  @override
  String get spaceActiveHint =>
      'Los miembros pueden publicar, escribir en los canales y entrar en las salas de voz.';

  @override
  String get spaceArchivedTitle => 'La comunidad está archivada';

  @override
  String get spaceArchivedHint =>
      'El historial se puede seguir leyendo, pero los mensajes, las publicaciones, las reacciones, las salas de voz y los ajustes son de solo lectura.';

  @override
  String get spaceDeletedTitle => 'La comunidad está pendiente de eliminación';

  @override
  String get spaceDeletedHint =>
      'El contenido está oculto y toda la actividad detenida. La propietaria puede restaurar la comunidad hasta que termine el periodo de recuperación.';

  @override
  String get spaceDeleteTitle => '¿Eliminar la comunidad?';

  @override
  String get spaceDeleteConfirm =>
      'La comunidad se podrá recuperar durante 7 días. Después, las copias locales cifradas se purgan en segundo plano y las instantáneas antiguas ya no pueden restaurarlas.';

  @override
  String get spaceDeleteAction => 'Eliminar comunidad';

  @override
  String get spaceDeleteHint =>
      'Inicia un periodo de recuperación de 7 días antes de la limpieza física.';

  @override
  String spaceRecoveryUntil(String date) {
    return 'La recuperación está disponible hasta el $date';
  }

  @override
  String get spaceArchiveTitle => '¿Archivar la comunidad?';

  @override
  String get spaceArchiveConfirm =>
      'Esto crea un límite firmado por la propietaria y deja la comunidad en solo lectura en todos los dispositivos. Podrás restaurarla más adelante.';

  @override
  String get spaceArchiveAction => 'Archivar';

  @override
  String get spaceRestoreTitle => '¿Restaurar la comunidad?';

  @override
  String get spaceRestoreConfirm =>
      'El contenido nuevo empezará en una época de ciclo de vida firmada y nueva. El historial archivado sigue disponible.';

  @override
  String get spaceRestoreAction => 'Restaurar';

  @override
  String spaceMembers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count miembros',
      one: '1 miembro',
    );
    return '$_temp0';
  }

  @override
  String get spaceMemberAdd => 'Invitar a un miembro';

  @override
  String get spaceNoContactsToAdd =>
      'Todos los contactos aceptados ya son miembros';

  @override
  String get spaceInviteSent =>
      'Invitación enviada. La pertenencia y las claves siguen siendo privadas hasta que la acepten.';

  @override
  String get spaceInvitesTitle => 'Invitaciones';

  @override
  String get spaceSecretInviteTitle => 'Comunidad secreta';

  @override
  String spaceInviteFrom(String peer) {
    return 'De $peer';
  }

  @override
  String get spaceInviteAccept => 'Aceptar';

  @override
  String get spaceInviteDecline => 'Rechazar';

  @override
  String get spaceInviteJoining =>
      'Aceptada · esperando la pertenencia verificada';

  @override
  String get spaceJoinAction => 'Unirse con un enlace';

  @override
  String get spaceJoinDialogTitle => 'Unirse a una comunidad';

  @override
  String get spaceJoinCodeHint => 'Pega un enlace xveil://space';

  @override
  String get spaceJoinSafetyHint =>
      'Las comunidades públicas no requieren aprobación. Un administrador debe estar conectado para completar la conexión.';

  @override
  String get spaceJoinRequestSent =>
      'Conectando con la comunidad. Aparecerá automáticamente en tu lista.';

  @override
  String get spaceJoinRequestsTitle => 'Conexiones a la comunidad';

  @override
  String spaceJoinRequestFrom(String peer) {
    return '$peer se está conectando';
  }

  @override
  String get spaceJoinRequestPending => 'Conectando con la comunidad';

  @override
  String get spaceJoinRequestApproved => 'Recibiendo datos de la comunidad';

  @override
  String get spaceJoinRequestDeclined => 'Rechazada';

  @override
  String get spaceMembershipStatusTitle => 'Estado de la pertenencia';

  @override
  String get spaceMembershipPending => 'Pertenencia pendiente';

  @override
  String get spaceMembershipActive => 'Miembro activo';

  @override
  String get spaceMembershipSuspended => 'Pertenencia suspendida';

  @override
  String spaceMembershipSuspendedUntil(String until) {
    return 'Pertenencia suspendida hasta el $until';
  }

  @override
  String get spaceMembershipLeft => 'Ya no es miembro';

  @override
  String get spaceMembershipBanned => 'Pertenencia vetada';

  @override
  String get spaceJoinDismiss => 'Descartar';

  @override
  String get spaceJoinRetry => 'Reintentar conexión';

  @override
  String get spaceJoinLinkTitle => 'Enlace público para unirse';

  @override
  String get spaceJoinLinkHint =>
      'Cualquiera con este enlace puede unirse sin aprobación. Puedes revocarlo. Un administrador debe estar conectado para completar la conexión.';

  @override
  String get spaceJoinLinkCreate => 'Crear enlace';

  @override
  String get spaceJoinLinkCopy => 'Copiar enlace';

  @override
  String get spaceJoinLinkRevoke => 'Revocar enlace';

  @override
  String get spaceJoinLinkCopied => 'Enlace para unirse copiado';

  @override
  String get spaceJoinLinkRevoked => 'Enlace para unirse revocado';

  @override
  String get spaceRecommendationsTitle => 'Recomendaciones';

  @override
  String get spaceRecommendationsHint =>
      'Crea una campaña pública firmada. Después los miembros podrán recomendar esta comunidad solo a los contactos que elijan de forma explícita.';

  @override
  String get spaceRecommendationCreate => 'Crear campaña';

  @override
  String get spaceRecommendationTextHint =>
      'Lo que los miembros pueden enviar junto con la tarjeta de la comunidad';

  @override
  String get spaceRecommendationShare => 'Recomendar la comunidad';

  @override
  String get spaceRecommendationSelectCampaign => 'Elige una campaña';

  @override
  String get spaceRecommendationSelectContact => 'Elige a quién enviarla';

  @override
  String get spaceRecommendationRevoke => 'Revocar campaña';

  @override
  String get spaceRecommendationSent => 'Recomendación enviada';

  @override
  String get spaceRecommendationDuplicate =>
      'Esta campaña ya se envió a ese contacto';

  @override
  String get spaceRecommendationRateLimited =>
      'Se alcanzó el límite de recomendaciones. Inténtalo más tarde.';

  @override
  String get spaceRecommendationAlreadyMember => 'Este contacto ya es miembro';

  @override
  String get spaceRecommendationEmpty =>
      'No hay campañas de recomendación activas';

  @override
  String get spaceRecommendationReceive => 'Recomendaciones de comunidades';

  @override
  String get spaceRecommendationReceiveHint =>
      'Permite que los contactos aceptados envíen tarjetas de comunidades. Si lo desactivas, las recomendaciones nuevas se descartan en silencio.';

  @override
  String get spaceRecommendationPolicyEnabled =>
      'Permitir recomendaciones de comunidades';

  @override
  String get spaceRecommendationPolicyDisabled =>
      'Recomendaciones de comunidades desactivadas';

  @override
  String get spaceRecommendationPolicyHint =>
      'Ajuste firmado para toda la comunidad. Los límites antispam son fijos y no se pueden debilitar.';

  @override
  String get spaceRecommendationSentAuditTitle => 'Recomendaciones enviadas';

  @override
  String get spaceRecommendationSentAuditHint =>
      'Registro local cifrado. Revocar retira la tarjeta elegida en ambos lados.';

  @override
  String get spaceRecommendationSentAuditEmpty =>
      'No se ha enviado ninguna recomendación desde este dispositivo';

  @override
  String spaceRecommendationSentTo(String recipient) {
    return 'Enviada a $recipient';
  }

  @override
  String get spaceRecommendationSentRevoked => 'revocada';

  @override
  String get spaceRecommendationSentRevoke =>
      'Revocar la recomendación enviada';

  @override
  String get spacePolicyAuditRecommendations => 'Política de recomendaciones';

  @override
  String get spaceRoleLabel => 'Rol en la comunidad';

  @override
  String get spaceRoleOwner => 'Propietaria';

  @override
  String get spaceRoleAdmin => 'Administrador';

  @override
  String get spaceRoleMember => 'Miembro';

  @override
  String get spaceAccessTitle => 'Roles y acceso';

  @override
  String get spaceAccessHint =>
      'Conjuntos de permisos reutilizables, grupos de participantes y roles asignados directamente. Cada cambio se firma y queda auditado.';

  @override
  String get spacePolicyAuditTitle => 'Auditoría de políticas';

  @override
  String get spacePolicyAuditHint =>
      'Cambios firmados de acceso y conservación. Las entradas no se pueden editar ni borrar.';

  @override
  String get spaceSealHistoryTitle => 'Sellar el historial inicial';

  @override
  String get spaceSealHistoryHint =>
      'Avalar, como propietario, las operaciones que este espacio ya aplicó, para que el orden deje de decidirlas de nuevo.';

  @override
  String get spaceSealHistoryConfirm =>
      'El registro de control se ordena sin relojes, porque la fecha la pone quien escribe la fila. Las filas escritas antes de ese orden no enlazan con el ascenso que las autorizó, así que una acción de moderación puede releerse como no autorizada.\n\nSellar deja constancia de tu palabra, como propietario, sobre todo lo que este dispositivo ha aceptado hasta ahora. No deshace los veredictos ya alcanzados aquí y no concede ningún poder nuevo: las firmas, las cadenas y la autoridad retirada siguen vigentes. Lo que hace es dejar de plantear la pregunta otra vez.';

  @override
  String get spaceSealHistoryAction => 'Sellar';

  @override
  String get spaceSealHistoryDone => 'Historial inicial sellado.';

  @override
  String get spacePolicyAuditEmpty =>
      'Todavía no se ha firmado ningún cambio de política.';

  @override
  String get spacePolicyAuditAccess => 'Política de acceso';

  @override
  String get spacePolicyAuditRetention => 'Política de conservación';

  @override
  String spacePolicyAuditAccessSummary(
    int revision,
    int roles,
    int groups,
    int assignments,
  ) {
    return 'Revisión $revision · $roles roles · $groups grupos · $assignments asignaciones directas';
  }

  @override
  String spacePolicyAuditSignedBy(String author) {
    return 'Firmado por $author';
  }

  @override
  String get spacePolicyAuditScopeSpace => 'Toda la comunidad';

  @override
  String spacePolicyAuditScopeChannel(String channel) {
    return 'Canal $channel';
  }

  @override
  String get spacePolicyAuditRetentionInherit =>
      'hereda la política de la comunidad';

  @override
  String get spacePolicyAuditRetentionForever => 'conserva el historial';

  @override
  String get spacePolicyAuditMediaOnly => 'solo el contenido multimedia';

  @override
  String get spaceRecentActionsTitle => 'Acciones recientes';

  @override
  String get spaceRecentActionsHint =>
      'Historial administrativo firmado. Ves lo que permiten tus permisos.';

  @override
  String get spaceRecentActionsEmpty => 'Aquí todavía no se ha hecho nada.';

  @override
  String get spaceRecentActionsWithheld => 'Evento no disponible';

  @override
  String get spaceRecentActionsWithheldHint =>
      'Aquí ocurrió algo que tus permisos no alcanzan a ver.';

  @override
  String spaceRecentActionsBy(String author) {
    return 'por $author';
  }

  @override
  String spaceActionMemberAdded(String member) {
    return 'Añadió a $member';
  }

  @override
  String spaceActionMemberRemoved(String member) {
    return 'Expulsó a $member';
  }

  @override
  String spaceActionMemberLeft(String member) {
    return '$member se marchó';
  }

  @override
  String spaceActionRoleChanged(String member) {
    return 'Cambió el rol de $member';
  }

  @override
  String spaceActionOwnershipTransferred(String member) {
    return 'Cedió la propiedad a $member';
  }

  @override
  String spaceActionMemberMuted(String member) {
    return 'Silenció a $member';
  }

  @override
  String spaceActionMemberUnmuted(String member) {
    return 'Dejó de silenciar a $member';
  }

  @override
  String spaceActionMemberBanned(String member) {
    return 'Vetó a $member';
  }

  @override
  String spaceActionModerationApplied(String member) {
    return 'Moderó a $member';
  }

  @override
  String spaceActionModerationRevoked(String member) {
    return 'Levantó una medida de moderación sobre $member';
  }

  @override
  String get spaceActionChannelCreated => 'Creó un canal';

  @override
  String get spaceActionChannelUpdated => 'Modificó un canal';

  @override
  String get spaceActionSpaceRenamed => 'Cambió el nombre de la comunidad';

  @override
  String get spaceActionSpaceDescriptionChanged => 'Cambió la descripción';

  @override
  String get spaceActionSpaceProfileMediaChanged =>
      'Cambió el avatar o la portada';

  @override
  String get spaceActionRulesPublished => 'Publicó reglas nuevas';

  @override
  String spaceActionRulesAccepted(String member) {
    return '$member aceptó las reglas';
  }

  @override
  String get spaceActionAccessPolicyChanged => 'Cambió los roles y el acceso';

  @override
  String get spaceActionRetentionChanged =>
      'Cambió la política de conservación';

  @override
  String get spaceActionSpaceArchived => 'Archivó la comunidad';

  @override
  String get spaceActionSpaceDeleted => 'Eliminó la comunidad';

  @override
  String get spaceActionSpaceRestored => 'Restauró la comunidad';

  @override
  String get spaceActionPostPinChanged => 'Cambió la publicación fijada';

  @override
  String get spaceActionRecommendationCampaignChanged =>
      'Modificó una campaña de recomendación';

  @override
  String get spaceActionRecommendationPolicyChanged =>
      'Cambió la política de recomendaciones';

  @override
  String get spaceActionEncryptionRotated => 'Rotó la clave de cifrado';

  @override
  String get spaceActionCheckpointRecorded => 'Registró un punto de control';

  @override
  String spaceActionAuthorityWithdrawn(String member) {
    return 'Retiró retroactivamente la autoridad de $member';
  }

  @override
  String spaceActionAuthorityReturned(String member) {
    return 'Devolvió la autoridad a $member';
  }

  @override
  String get spaceActionOther => 'Realizó una acción administrativa';

  @override
  String spaceActionDetailChannel(String channel) {
    return 'Canal «$channel»';
  }

  @override
  String spaceActionDetailNewName(String name) {
    return 'Nombre nuevo: $name';
  }

  @override
  String spaceActionDetailRole(String role) {
    return 'Rol: $role';
  }

  @override
  String spaceActionDetailModeration(String action) {
    return 'Acción: $action';
  }

  @override
  String get spaceAccessDelegatedHint =>
      'Solo puedes gestionar roles por debajo de tu techo de permisos actual. Tus propios roles y los de otros gestores están bloqueados.';

  @override
  String get spaceAccessEmpty =>
      'Todavía no hay roles personalizados. Los roles integrados de la comunidad siguen aplicándose.';

  @override
  String get spaceAccessRoles => 'Roles personalizados';

  @override
  String get spaceAccessGroups => 'Grupos de participantes';

  @override
  String get spaceAccessRoleAdd => 'Añadir rol';

  @override
  String get spaceAccessRoleEdit => 'Editar rol';

  @override
  String get spaceAccessRoleDelete => 'Eliminar rol';

  @override
  String spaceAccessRoleDeleteConfirm(Object name) {
    return '¿Eliminar el rol «$name»? Sus asignaciones se retirarán en el mismo cambio firmado.';
  }

  @override
  String get spaceAccessRoleName => 'Nombre del rol';

  @override
  String spaceAccessRoleGrantSummary(num areas, num permissions) {
    String _temp0 = intl.Intl.pluralLogic(
      permissions,
      locale: localeName,
      other: '$permissions permisos',
      one: '1 permiso',
    );
    String _temp1 = intl.Intl.pluralLogic(
      areas,
      locale: localeName,
      other: '$areas áreas',
      one: '1 área',
    );
    return '$_temp0 · $_temp1';
  }

  @override
  String get spaceAccessPermissionAreas => 'Áreas de permisos';

  @override
  String get spaceAccessAddArea => 'Añadir otra área';

  @override
  String get spaceAccessAddDenyArea => 'Denegar un área';

  @override
  String get spaceAccessDenyScopeLabel => 'Área denegada';

  @override
  String get spaceAccessScopeLabel => 'Área';

  @override
  String get spaceAccessScopeTarget => 'Categoría o canal';

  @override
  String get spaceAccessScopeSpace => 'Toda la comunidad';

  @override
  String get spaceAccessScopeCategory => 'Categoría';

  @override
  String get spaceAccessScopeChannel => 'Canal';

  @override
  String get spaceAccessScopePosts => 'Publicaciones';

  @override
  String get spaceAccessScopeModeration => 'Moderación';

  @override
  String get spaceAccessScopeMembers => 'Miembros';

  @override
  String get spaceAccessScopeRoles => 'Roles';

  @override
  String get spaceAccessScopeSettings => 'Ajustes';

  @override
  String get spaceAccessScopeEncryption => 'Cifrado';

  @override
  String get spaceAccessScopeStorage => 'Almacenamiento';

  @override
  String get spaceAccessGroupAdd => 'Añadir grupo';

  @override
  String get spaceAccessGroupEdit => 'Editar grupo';

  @override
  String get spaceAccessGroupDelete => 'Eliminar grupo';

  @override
  String spaceAccessGroupDeleteConfirm(Object name) {
    return '¿Eliminar el grupo de participantes «$name»?';
  }

  @override
  String get spaceAccessGroupName => 'Nombre del grupo';

  @override
  String spaceAccessGroupSummary(num members, num roles) {
    String _temp0 = intl.Intl.pluralLogic(
      members,
      locale: localeName,
      other: '$members miembros',
      one: '1 miembro',
    );
    String _temp1 = intl.Intl.pluralLogic(
      roles,
      locale: localeName,
      other: '$roles roles',
      one: '1 rol',
    );
    return '$_temp0 · $_temp1';
  }

  @override
  String get spaceAccessDirectRoles => 'Asignar roles personalizados';

  @override
  String get spaceAccessNoRoles =>
      'Crea un rol personalizado antes de asignarlo.';

  @override
  String get spacePermissionView => 'Ver la comunidad';

  @override
  String get spacePermissionDistributeContent => 'Distribuir contenido';

  @override
  String get spacePermissionPublishMessages => 'Publicar mensajes';

  @override
  String get spacePermissionPublishPosts => 'Publicar entradas';

  @override
  String get spacePermissionManagePosts => 'Gestionar publicaciones';

  @override
  String get spacePermissionManageRecommendations =>
      'Gestionar recomendaciones';

  @override
  String get spacePermissionEnterVoice => 'Entrar en canales de voz';

  @override
  String get spacePermissionManageMembers => 'Gestionar miembros';

  @override
  String get spacePermissionManageRoles => 'Gestionar roles';

  @override
  String get spacePermissionModerate => 'Moderar';

  @override
  String get spacePermissionManageSettings => 'Gestionar ajustes';

  @override
  String get spacePermissionManageEncryption => 'Gestionar el cifrado';

  @override
  String get spacePermissionManageStorage =>
      'Gestionar almacenamiento y conservación';

  @override
  String get spacePermissionManageChannels => 'Gestionar canales';

  @override
  String get spaceMemberMuted =>
      'No puede publicar hasta que se le permita de nuevo';

  @override
  String get spaceMemberUnmute => 'Permitir publicar';

  @override
  String get spaceMemberPromote => 'Hacer administrador';

  @override
  String get spaceMemberDemote => 'Hacer miembro';

  @override
  String get spaceMemberRemove => 'Expulsar de la comunidad';

  @override
  String spaceMemberRemoveConfirm(String member) {
    return '¿Expulsar a $member y rotar las claves de acceso?';
  }

  @override
  String get spaceMemberBan => 'Vetar en la comunidad';

  @override
  String spaceMemberBanConfirm(String member) {
    return '¿Vetar de forma permanente a $member? Se revocará su pertenencia y se rotarán las claves de acceso protegidas. La acción firmada queda en el historial de moderación y se puede recurrir.';
  }

  @override
  String get spaceMemberTransferOwnership => 'Transferir la propiedad';

  @override
  String spaceMemberTransferOwnershipConfirm(String member) {
    return '¿Transferir la propiedad a $member? Pasarás a ser administrador, y solo la nueva propietaria podrá devolvértela.';
  }

  @override
  String get spaceAuthorityWithdraw => 'Retirar autoridad pasada';

  @override
  String get spaceAuthorityReturn => 'Devolver la autoridad';

  @override
  String spaceAuthorityWithdrawConfirm(String member) {
    return '¿A partir de qué momento deben dejar de contar las decisiones de $member? Los vetos y silencios que aplicó después se deshacen. El contenido eliminado y las rotaciones de claves no se pueden recuperar.';
  }

  @override
  String spaceAuthorityWithdrawSinceHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: 'Las últimas $hours horas',
      one: 'La última hora',
    );
    return '$_temp0';
  }

  @override
  String spaceAuthorityWithdrawSinceDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Los últimos $days días',
      one: 'El último día',
    );
    return '$_temp0';
  }

  @override
  String get spaceAuthorityWithdrawSinceAlways =>
      'Todo lo que haya decidido alguna vez';

  @override
  String get spaceRenameTitle => 'Cambiar el nombre de la comunidad';

  @override
  String get spaceRenameAction => 'Cambiar el nombre';

  @override
  String get spaceRenameDenied =>
      'No tienes permiso para cambiar el nombre de esta comunidad';

  @override
  String get spaceLeave => 'Salir de la comunidad';

  @override
  String get spaceLeaveConfirm =>
      'Perderás el acceso a sus canales y publicaciones. Las claves protegidas se rotarán para el resto de miembros.';

  @override
  String get spaceOwnerLeaveHint =>
      'Transfiere la propiedad a otro miembro antes de salir de la comunidad.';

  @override
  String get spaceReplicationTitle => 'Redistribución de copias';

  @override
  String spaceReplicationNeighbors(int count) {
    return 'Distribuir a través de $count miembros cercanos';
  }

  @override
  String get spaceReplicationHint =>
      'Las copias las guardan los miembros con permiso para distribuir contenido. Cuantos más, mejor disponibilidad y recuperación, a costa de tráfico en este dispositivo.';

  @override
  String get spaceYou => 'Tú';

  @override
  String get feedEmpty => 'Tus novedades están vacías';

  @override
  String get feedEmptyHint =>
      'Las publicaciones de las comunidades activadas aparecerán aquí en orden cronológico.';

  @override
  String get feedPostHide => 'Ocultar de Novedades';

  @override
  String get feedPostHidden => 'Publicación oculta de tus Novedades';

  @override
  String get feedPostUndo => 'Deshacer';

  @override
  String get feedPostHideFailed =>
      'No se pudo actualizar esta preferencia de Novedades';

  @override
  String get feedFilterTitle => 'Filtrar publicaciones';

  @override
  String get feedFilterAll => 'Todas';

  @override
  String get feedFilterApply => 'Aplicar';

  @override
  String get feedFilterEmptyHint =>
      'Ninguna publicación coincide con los filtros elegidos.';

  @override
  String get feedFilterUpdateFailed =>
      'No se pudo actualizar el filtro de Novedades';

  @override
  String get feedFilterMentionsOnly =>
      'Solo las publicaciones que me mencionan';

  @override
  String get feedFilterMentionsOnlyHint =>
      'Se compara el node_id canónico aunque se muestre el nombre de un contacto o un usuario de la DHT.';

  @override
  String get feedFilterTypesTitle => 'Tipo de publicación';

  @override
  String get feedFilterTimeTitle => 'Momento de la publicación';

  @override
  String get feedFilterTimeAll => 'Cualquier momento';

  @override
  String get feedFilterTimeHour => 'La última hora';

  @override
  String get feedFilterTimeDay => 'El último día';

  @override
  String get feedFilterTimeWeek => 'La última semana';

  @override
  String get feedFilterTimeMonth => 'El último mes';

  @override
  String get feedFilterTimeCustom => 'Fecha y hora personalizadas';

  @override
  String get feedFilterCommunitiesTitle => 'Comunidades';

  @override
  String get feedFilterAllCommunities => 'Todas las comunidades';

  @override
  String get chatsEmpty => 'Todavía no hay conversaciones';

  @override
  String get chatsEmptyHint => 'Empieza un chat nuevo para escribir a alguien';

  @override
  String get chatNewMessageHint => 'Mensaje';

  @override
  String get chatSend => 'Enviar';

  @override
  String get notificationNewMessage => 'Mensaje nuevo';

  @override
  String get notificationMention => 'Te han mencionado';

  @override
  String get notificationReply => 'Responder';

  @override
  String get notificationReplyHint => 'Mensaje…';

  @override
  String get notificationsTitle => 'Notificaciones';

  @override
  String get notificationsEnabled => 'Mostrar notificaciones';

  @override
  String get notificationsPreview => 'Vista previa del mensaje';

  @override
  String get notificationsPreviewHidden =>
      'Oculta («mensaje nuevo», sin remitente ni texto)';

  @override
  String get notificationsPreviewFull => 'Completa (remitente y texto)';

  @override
  String get mentionsTitle => 'Menciones';

  @override
  String get mentionsOpenTooltip => 'Todas las menciones';

  @override
  String get mentionsEmpty => 'Todavía no hay menciones';

  @override
  String get mentionsEmptyHint =>
      'Aquí aparecerán los mensajes, las publicaciones y los comentarios que te mencionen.';

  @override
  String get mentionsLoadFailed => 'No se pudieron cargar las menciones';

  @override
  String get chatRequestSent => 'Esperando respuesta: la entrega puede tardar';

  @override
  String get chatRequestResent => 'Enviado de nuevo — esperando aprobación';

  @override
  String get chatRequestNotDelivered =>
      'La solicitud está guardada en este dispositivo. La entrega a través del relé aún no se ha confirmado.';

  @override
  String get chatRequestResend => 'Enviar de nuevo';

  @override
  String get chatRequestCancel => 'Cancelar';

  @override
  String get chatRequestCancelTitle => '¿Cancelar la solicitud?';

  @override
  String get chatRequestCancelBody =>
      'Quita esta solicitud y la conversación de tu dispositivo. Si ya le llegó, es posible que la haya visto.';

  @override
  String get chatBlockedContact => 'Has bloqueado a este contacto';

  @override
  String chatHeldWhileBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count mensajes llegaron mientras este contacto estaba bloqueado',
      one: '1 mensaje llegó mientras este contacto estaba bloqueado',
    );
    return '$_temp0';
  }

  @override
  String get chatHeldShow => 'Mostrar';

  @override
  String get chatHeldDiscard => 'Eliminar';

  @override
  String get chatHeldLoadFailed =>
      'No se pudieron cargar los mensajes guardados mientras el contacto estaba bloqueado.';

  @override
  String get chatRequestHint => 'Escribe una solicitud de contacto…';

  @override
  String get chatAttachTooltip => 'Adjuntar un archivo';

  @override
  String get chatVoiceMicDenied => 'Acceso al micrófono denegado';

  @override
  String get chatVoiceTooltip => 'Mensaje de voz';

  @override
  String get chatVnoteTooltip => 'Mensaje de vídeo';

  @override
  String get attachmentPreviewPhoto => 'Foto';

  @override
  String get attachmentPreviewVideo => 'Vídeo';

  @override
  String get attachmentPreviewSticker => 'Adhesivo';

  @override
  String get stickerTitle => 'Adhesivos';

  @override
  String get stickerImport => 'Importar desde las fotos';

  @override
  String get groupCreateTitle => 'Nuevo chat de grupo';

  @override
  String get groupCreateAction => 'Crear';

  @override
  String get groupOperationFailed =>
      'No se pudo actualizar el grupo. Comprueba la red e inténtalo de nuevo.';

  @override
  String get groupEncrypted => 'Cifrado de extremo a extremo';

  @override
  String get groupEncryptionPending => 'Mejora del cifrado pendiente';

  @override
  String get groupNameHint => 'Nombre del chat de grupo';

  @override
  String get groupNoMessages => 'Todavía no hay mensajes';

  @override
  String get groupMembersTooltip => 'Miembros';

  @override
  String get groupSyncSettingsTooltip => 'Sincronización del chat';

  @override
  String get groupConvertToCommunity => 'Convertir en comunidad';

  @override
  String get groupHideAfterReadTitle => 'Ocultar tras leer';

  @override
  String get groupHideAfterReadLocalTitle =>
      'Ocultar tras leer (este dispositivo)';

  @override
  String get groupHideAfterReadSubtitle =>
      'Pide al dispositivo de cada miembro que oculte un mensaje pasado este plazo desde que se mostró allí por primera vez. El registro conserva el mensaje: ocultar es cosa de la pantalla, y un dispositivo puede no atender la petición.';

  @override
  String get groupHideAfterReadLocalSubtitle =>
      'Solo este dispositivo. Si el grupo también pide un plazo, gana el más corto.';

  @override
  String get groupDisappearingTooltip => 'Mensajes temporales';

  @override
  String get groupDisappearingTitle => 'Mensajes temporales';

  @override
  String get groupDisappearingSubtitle =>
      'Los mensajes de este grupo se borran para TODOS al vencer el plazo. Solo el propietario puede cambiarlo, y los miembros con una versión antigua conservan sus copias.';

  @override
  String get groupDisappearingOff => 'No borrar';

  @override
  String get groupDisappearingCustom => 'Personalizado';

  @override
  String get groupDisappearingCustomTitle => 'Plazo personalizado';

  @override
  String get groupDisappearingMinutesSuffix => 'min';

  @override
  String get groupDisappearingFailed => 'No se pudo cambiar el plazo';

  @override
  String get groupConvertConfirm =>
      'Este chat pasa a ser una comunidad con canales, publicaciones y novedades. Se conservan los miembros y el historial. Se moverá a Comunidades. Esto no se puede deshacer.';

  @override
  String get groupConvertAction => 'Convertir';

  @override
  String get groupSyncNeighborsTitle => 'Sincronización del chat';

  @override
  String groupSyncNeighborsLabel(int count) {
    return 'Vecinos: $count';
  }

  @override
  String get groupRouteSyncPending =>
      'La sincronización del grupo sigue pendiente. Hay actualizaciones o confirmaciones en cola. Es posible que los destinatarios ya hayan recibido los mensajes.';

  @override
  String get communityRouteSyncPending =>
      'La sincronización de la comunidad sigue pendiente. Hay actualizaciones o confirmaciones en cola. Es posible que los destinatarios ya hayan recibido los mensajes.';

  @override
  String get groupRouteCheck => 'Comprobar conexiones del grupo';

  @override
  String groupRouteDirect(int count, int ygg) {
    return 'Miembros con conexión directa — $count. Por Yggdrasil — $ygg.';
  }

  @override
  String groupRouteMediaDenied(int count) {
    return 'Miembros conectados sin permiso para audio y vídeo directos en llamadas grupales — $count. Se requiere un contacto aceptado y permiso en tus ajustes P2P.';
  }

  @override
  String groupRouteMediaUnknown(int count) {
    return 'Miembros conectados cuyo permiso de conexión directa en llamadas grupales no se pudo comprobar — $count.';
  }

  @override
  String groupRouteFilesDenied(int count) {
    return 'Miembros conectados de los que tus ajustes P2P impiden descargar adjuntos directamente — $count. Otro miembro con permiso podría tener una copia.';
  }

  @override
  String groupRouteFilesUnknown(int count) {
    return 'Miembros conectados cuyo permiso de descarga directa no se pudo comprobar — $count.';
  }

  @override
  String groupRouteNostr(int count) {
    return 'Otros miembros con respuesta reciente de un relé Nostr — $count. Solo los destinatarios pueden confirmar la entrega.';
  }

  @override
  String groupRouteDisabled(int count) {
    return 'Chats con actualizaciones de grupo por Nostr desactivadas en este dispositivo — $count. Ambos contactos deben activarlas en el chat privado.';
  }

  @override
  String groupRouteRefreshNeeded(int count) {
    return 'Miembros sin certificados de contacto confirmados para Nostr — $count. Conéctate directamente en Veil para intentar renovarlos.';
  }

  @override
  String groupRouteWaiting(int count) {
    return 'Miembros sin respuesta reciente de los relés de Nostr — $count.';
  }

  @override
  String groupRouteRejected(int count) {
    return 'Chats en los que todos los relés de Nostr que respondieron rechazaron la última publicación — $count. Revisa los relés elegidos en esos chats privados.';
  }

  @override
  String groupRouteUnconfirmed(int count) {
    return 'Chats en los que ningún relé de Nostr confirmó la última publicación — $count.';
  }

  @override
  String groupRoutePreparationFailed(int count) {
    return 'Chats en los que xVeil no pudo preparar la última publicación para Nostr — $count.';
  }

  @override
  String groupRoutePaused(int count) {
    return 'Nostr está en pausa para $count miembros. Los ajustes del chat solo lo permiten cuando no hay relés de Veil conectados.';
  }

  @override
  String groupRoutePartial(int count) {
    return 'Miembros sin conexión directa — $count.';
  }

  @override
  String get groupRouteLimit =>
      'Nostr permite enviar mensajes de grupos y canales, solicitudes de adjuntos y avisos de disponibilidad. Las llamadas y los archivos requieren otra conexión. Para encontrar una ruta directa mediante Nostr, ambos contactos deben permitir P2P y el intercambio de direcciones. También hace falta una dirección accesible. Los mensajes en cola se reintentan automáticamente.';

  @override
  String get groupSyncNeighborsHint =>
      'Con cuántos miembros intercambia este dispositivo el historial del chat. Más vecinos mejoran la redundancia, pero gastan más tráfico. Este ajuste es local de este dispositivo.';

  @override
  String get groupRenameTitle => 'Cambiar el nombre del grupo';

  @override
  String get groupRenameAction => 'Cambiar el nombre';

  @override
  String get groupRenameDenied =>
      'No tienes permiso para cambiar el nombre de este grupo';

  @override
  String groupMembers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count miembros',
      one: '1 miembro',
    );
    return '$_temp0';
  }

  @override
  String get groupReply => 'Responder';

  @override
  String get groupAddMember => 'Añadir';

  @override
  String get groupMute => 'Silenciar';

  @override
  String get groupUnmute => 'Dejar de silenciar';

  @override
  String get groupPromote => 'Hacer administrador';

  @override
  String get groupDemote => 'Quitar administrador';

  @override
  String get groupRemove => 'Expulsar del grupo';

  @override
  String get groupLeave => 'Salir del grupo';

  @override
  String get groupLeaveConfirm =>
      'Dejarás de recibir los mensajes de este grupo.';

  @override
  String get groupNoContactsToAdd => 'No quedan contactos por añadir';

  @override
  String get groupImageOnly => 'Elige un archivo de imagen';

  @override
  String get groupImageTooLarge =>
      'La imagen es demasiado grande para enviarla incrustada';

  @override
  String get reactorsTitle => 'Reacciones';

  @override
  String get reactorsYou => 'Tú';

  @override
  String get settingsShowReactions => 'Mostrar reacciones';

  @override
  String get settingsShowReactionsHint =>
      'Las fichas de reacción bajo los mensajes y la barra de reacción rápida del menú del mensaje. Ocultarlas es solo local: las reacciones se siguen sincronizando.';

  @override
  String get stickerEmpty =>
      'Todavía no hay adhesivos: importa tus propias imágenes';

  @override
  String get stickerSharePack => 'Compartir el paquete';

  @override
  String get stickerPackTitle => 'Paquete de adhesivos';

  @override
  String get stickerPackDownload => 'Descargar';

  @override
  String get stickerPackInstall => 'Instalar';

  @override
  String stickerImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count adhesivos añadidos',
      one: '1 adhesivo añadido',
    );
    return '$_temp0';
  }

  @override
  String get stickerPackChooseTarget => '¿A qué paquete lo añadimos?';

  @override
  String get stickerPackNew => 'Paquete nuevo…';

  @override
  String get stickerPackNameHint => 'Nombre del paquete';

  @override
  String get stickerPackRename => 'Cambiar el nombre';

  @override
  String get stickerPackDelete => 'Eliminar el paquete';

  @override
  String stickerPackDeleteConfirm(String name) {
    return '¿Eliminar «$name» y sus adhesivos?';
  }

  @override
  String get stickerPackUnsigned => 'Paquete sin firmar';

  @override
  String stickerPackSignedBy(String author) {
    return 'Firmado por $author';
  }

  @override
  String get stickerPackBadSignature =>
      'Falló la comprobación de la firma: el paquete no se instaló';

  @override
  String get chatVnoteDenied => 'Acceso a la cámara o al micrófono denegado';

  @override
  String get chatVoiceRecordFailed => 'No se pudo grabar: inténtalo de nuevo';

  @override
  String get chatVoiceTranscribe => 'Transcribir';

  @override
  String get chatVoiceTranscribing => 'Transcribiendo…';

  @override
  String get chatVoiceTranscribeAs => 'Leer en otro idioma…';

  @override
  String get chatVoiceTranscribeLanguage => 'Idioma';

  @override
  String get chatVoiceTranscribeFailed => 'No se pudo transcribir';

  @override
  String get chatFileSave => 'Guardar';

  @override
  String get chatFileSaved => 'Archivo guardado';

  @override
  String get chatFileSaveFailed => 'No se pudo guardar el archivo';

  @override
  String get chatFileIntegrityFailed =>
      'No se pudo verificar la integridad del archivo adjunto. Vuelve a obtenerlo.';

  @override
  String get chatFileTooLarge => 'El archivo es demasiado grande';

  @override
  String get chatFileUnreadable => 'No se pudo leer el archivo';

  @override
  String get chatAttachmentSendFailed =>
      'No se pudo enviar el archivo adjunto. Inténtalo de nuevo.';

  @override
  String get chatDraftSaveFailed =>
      'No se pudo guardar tu mensaje. Inténtalo de nuevo.';

  @override
  String get chatRequestQueueFailed =>
      'Tu saludo se guardó en el chat. No se pudo poner la solicitud en cola.';

  @override
  String get chatMsgEdit => 'Editar';

  @override
  String get chatMsgDeleteForEveryone => 'Eliminar para todos';

  @override
  String get chatMsgDeleteForMe => 'Eliminar para mí';

  @override
  String get chatMsgCopy => 'Copiar el texto';

  @override
  String get chatMsgCopied => 'Copiado';

  @override
  String get chatLoadEarlier => 'Cargar mensajes anteriores';

  @override
  String get settingsChatPageSize => 'Mensajes por página';

  @override
  String get settingsChatPageSizeHint =>
      'Cuántos mensajes recientes carga un chat; los más antiguos se cargan cuando hacen falta';

  @override
  String get settingsCloseToTray => 'Cerrar a la bandeja';

  @override
  String get settingsCloseToTrayHint =>
      'Al cerrar la ventana se oculta en la bandeja del sistema y sigue funcionando, así que los mensajes y las notificaciones siguen llegando. Desactivado: cerrar equivale a salir.';

  @override
  String get navStorage => 'Almacenamiento';

  @override
  String get navVideo => 'Vídeo';

  @override
  String get navMusic => 'Música';

  @override
  String get mediaAll => 'Todo';

  @override
  String get mediaDevice => 'En este dispositivo';

  @override
  String get mediaCloud => 'Nube';

  @override
  String get mediaChannels => 'Canales';

  @override
  String get mediaFavorites => 'Favoritos';

  @override
  String get mediaHistory => 'Historial';

  @override
  String get mediaImport => 'Importar copias privadas';

  @override
  String get mediaImportFailed =>
      'No se pudieron importar algunos archivos. Comprueba su disponibilidad y el espacio libre.';

  @override
  String get mediaPlaylistName => 'Nombre de la lista';

  @override
  String get mediaNewPlaylist => 'Nueva lista';

  @override
  String get mediaPlaylists => 'Listas de reproducción';

  @override
  String get mediaAddToPlaylist => 'Añadir a una lista';

  @override
  String get mediaAddedToPlaylist => 'Añadido a la lista';

  @override
  String get mediaRemoveLocal => 'Eliminar copia local';

  @override
  String get mediaRemoveLocalBody =>
      'Se elimina la copia importada de esta identidad, no el archivo original ni el contenido de la nube o los canales.';

  @override
  String get mediaUnavailable => 'Contenido no disponible';

  @override
  String get mediaUpdateFailed => 'No se pudo actualizar la biblioteca.';

  @override
  String get mediaPlayAll => 'Reproducir lista';

  @override
  String get mediaEditPlaylist => 'Editar lista';

  @override
  String get mediaSomeUnavailable =>
      'Algunos elementos no están disponibles o aún no se han cargado.';

  @override
  String get mediaImporting => 'Importando una copia privada';

  @override
  String get mediaPreparing => 'Preparando el contenido';

  @override
  String get mediaStopWaiting => 'Dejar de esperar';

  @override
  String get mediaSourceError => 'No se pudieron leer algunas fuentes.';

  @override
  String get mediaRetry => 'Reintentar';

  @override
  String get mediaEmpty => 'No hay contenido en esta selección.';

  @override
  String get mediaLoadOlder => 'Cargar publicaciones anteriores';

  @override
  String get mediaAddFavorite => 'Añadir a favoritos';

  @override
  String get mediaRemoveFavorite => 'Quitar de favoritos';

  @override
  String get mediaDeletePlaylist => 'Eliminar lista';

  @override
  String get mediaDeletePlaylistBody =>
      'Solo se elimina la lista; se conservan los archivos.';

  @override
  String get mediaPlaybackSettings => 'Ajustes de reproducción';

  @override
  String get mediaPlaybackSpeed => 'Velocidad';

  @override
  String get mediaPlaybackVolume => 'Volumen';

  @override
  String get mediaAudioTrack => 'Pista de audio';

  @override
  String mediaTrackNumber(int number) {
    return 'Pista $number';
  }

  @override
  String get mediaSubtitles => 'Subtítulos';

  @override
  String get mediaSubtitlesOff => 'Desactivados';

  @override
  String get mediaLoadSubtitles => 'Abrir subtítulos (SRT, VTT)';

  @override
  String get mediaSubtitleFailed =>
      'No se pudo leer el archivo de subtítulos. Usa SRT o VTT en UTF-8 de hasta 2 MB.';

  @override
  String get mediaPlaybackSettingFailed =>
      'El reproductor no pudo aplicar un ajuste.';

  @override
  String get mediaFullView => 'Expandir reproductor';

  @override
  String get mediaExitFullView => 'Salir de vista ampliada';

  @override
  String get mediaShuffle => 'Orden aleatorio';

  @override
  String get mediaShuffleBody =>
      'Mezcla los próximos elementos sin interrumpir el actual.';

  @override
  String get mediaRepeat => 'Repetir';

  @override
  String get mediaRepeatOff => 'Desactivado';

  @override
  String get mediaRepeatAll => 'Toda la cola';

  @override
  String get mediaRepeatOne => 'Elemento actual';

  @override
  String get mediaSort => 'Ordenar biblioteca';

  @override
  String get mediaSortRecent => 'Más recientes';

  @override
  String get mediaSortTitle => 'Por título';

  @override
  String get mediaSortSize => 'Por tamaño';

  @override
  String get mediaLibrarySettings => 'Ajustes de biblioteca';

  @override
  String get mediaQueue => 'Cola de reproducción';

  @override
  String get mediaNowPlaying => 'En reproducción';

  @override
  String get mediaPlayNow => 'Reproducir ahora';

  @override
  String get mediaPrevious => 'Anterior';

  @override
  String get mediaNext => 'Siguiente';

  @override
  String get mediaResumeQueue => 'Continuar cola guardada';

  @override
  String get mediaClearQueue => 'Borrar cola guardada';

  @override
  String get mediaAddToQueue => 'Añadir a la cola';

  @override
  String get mediaPlayNext => 'Reproducir a continuación';

  @override
  String get mediaAddedToQueue => 'Añadido a la cola';

  @override
  String get mediaQueueSelected => 'Elemento seleccionado';

  @override
  String mediaQueueLimit(int number) {
    return 'Elige hasta $number elementos por cola. Reduce la selección o usa una lista.';
  }

  @override
  String get mediaCreatorStudio => 'Estudio del creador';

  @override
  String get mediaPublishVideo => 'Publicar vídeo';

  @override
  String get mediaCreatorAdvanced => 'Opciones avanzadas de vídeo';

  @override
  String get mediaAddCover => 'Añadir portada';

  @override
  String get mediaReplaceCover => 'Cambiar portada';

  @override
  String get mediaCover => 'Portada';

  @override
  String get mediaAddSubtitleTrack => 'Añadir subtítulos (SRT, VTT)';

  @override
  String mediaSubtitleTrackCount(int number) {
    return 'Pistas de subtítulos: $number';
  }

  @override
  String get mediaVideoTags => 'Categorías y etiquetas';

  @override
  String get mediaVideoTagsHint =>
      'Hasta 12 etiquetas separadas por comas. Aparecen como hashtags en la descripción.';

  @override
  String get mediaTagInvalid =>
      'Comprueba las etiquetas: hasta 12, letras, números, guiones o guiones bajos.';

  @override
  String get mediaSupplementFailed =>
      'No se pudo adjuntar la portada o los subtítulos. Comprueba el formato, tamaño y acceso.';

  @override
  String get mediaVideoRequired => 'Selecciona un archivo de vídeo principal.';

  @override
  String get mediaInvalidVideoSupplements =>
      'La portada y los subtítulos pertenecen a un único vídeo. Selecciona un vídeo o retira los materiales adicionales.';

  @override
  String get mediaCreatorAudioHint =>
      'Para varios idiomas de audio, sube un vídeo que contenga las pistas. El espectador podrá seleccionarlas en reproductores compatibles.';

  @override
  String get mediaCreatorChannelHint =>
      'Elige un canal para gestionar tus vídeos. Sus reglas determinan quién puede publicar y verlos.';

  @override
  String get mediaCreatorNoChannels => 'Aún no perteneces a ningún canal.';

  @override
  String get mediaMembersOnly => 'Solo miembros';

  @override
  String get mediaAudienceUnknown => 'Audiencia desconocida';

  @override
  String get mediaCreatorCanPublish => 'Puede publicar';

  @override
  String get mediaCreatorManageOnly => 'Ver publicaciones propias';

  @override
  String get mediaSubtitleUnavailable =>
      'No se pudo cargar esta pista de subtítulos.';

  @override
  String get mediaLoadingSubtitles => 'Cargando subtítulos';

  @override
  String get mediaVideoComments => 'Comentarios';

  @override
  String get mediaOpenChannel => 'Abrir canal';

  @override
  String get mediaAllTopics => 'Todos los temas';

  @override
  String get mediaVideoDetails => 'Detalles del vídeo';

  @override
  String get navMenuTiles => 'Menú';

  @override
  String get cloudTitle => 'Nube personal';

  @override
  String get cloudUnavailable =>
      'La sincronización con la nube no está disponible hasta que el nodo esté listo';

  @override
  String get cloudEmpty => 'Tu nube está vacía';

  @override
  String get cloudEmptyHint =>
      'Los archivos y las notas se cifran localmente y solo se replican entre tus propios dispositivos vinculados.';

  @override
  String get cloudAdd => 'Añadir a la nube';

  @override
  String get cloudAddFile => 'Añadir archivo';

  @override
  String get cloudAddNote => 'Nota nueva';

  @override
  String get cloudImported => 'Archivo añadido a tu nube';

  @override
  String get cloudImportFailed => 'No se pudo importar el archivo';

  @override
  String get cloudLoadFailed => 'No se pudo cargar el índice de la nube';

  @override
  String get cloudIndexUnreadable =>
      'El índice guardado está incompleto o contiene registros que esta versión no puede leer.';

  @override
  String get cloudReplication => 'Mantener en este dispositivo';

  @override
  String get cloudModeAll => 'Todo';

  @override
  String get cloudModeSelected => 'Lo seleccionado';

  @override
  String get cloudModeIndex => 'Solo el índice';

  @override
  String get cloudModeAllHint =>
      'Descargar automáticamente todos los elementos de la nube';

  @override
  String get cloudModeSelectedHint =>
      'Descargar automáticamente en este dispositivo solo los archivos y notas marcados en sus menús';

  @override
  String get cloudModeIndexHint =>
      'Mostrar el índice y descargar solo cuando haga falta';

  @override
  String get cloudLocal => 'en este dispositivo';

  @override
  String get cloudRemote => 'en la nube';

  @override
  String get cloudChangedElsewhere => 'cambiado en otro dispositivo';

  @override
  String get cloudUsage => 'Almacenamiento usado';

  @override
  String get cloudUsageOnThisDevice => 'En este dispositivo';

  @override
  String get cloudUsageInCloud => 'Todo el índice';

  @override
  String get cloudUsageByDevice => 'Por dispositivo';

  @override
  String get cloudUsageThisDevice => 'este dispositivo';

  @override
  String cloudUsageItems(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count elementos',
      one: '1 elemento',
      zero: 'ningún elemento',
    );
    return '$_temp0';
  }

  @override
  String cloudUsageNotHeldHere(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count elementos no están aquí',
      one: '1 elemento no está aquí',
      zero: 'está todo aquí',
    );
    return '$_temp0';
  }

  @override
  String cloudReplicas(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count copias verificadas',
      one: '1 copia verificada',
      zero: 'sin copias verificadas',
    );
    return '$_temp0';
  }

  @override
  String get cloudDownload => 'Descargar a este dispositivo';

  @override
  String get cloudExport => 'Guardar en un archivo…';

  @override
  String get cloudExportDone => 'Archivo guardado';

  @override
  String get cloudExportFailed => 'No se pudo guardar el archivo';

  @override
  String get cloudShare => 'Compartir con un contacto';

  @override
  String get cloudShareTitle => 'Compartir con';

  @override
  String get cloudNoContacts =>
      'No hay contactos aceptados con quien compartir';

  @override
  String get cloudShared => 'Archivo compartido';

  @override
  String get cloudShareFailed => 'No se pudo compartir el archivo';

  @override
  String get cloudPublicLink => 'Enlace privado';

  @override
  String get cloudPublicCopy => 'Copiar enlace';

  @override
  String get cloudPublicCopied => 'Enlace privado copiado';

  @override
  String get cloudPublicRevoke => 'Revocar enlace';

  @override
  String get cloudPublicRevoked =>
      'Enlace revocado; las descargas ya hechas no se pueden borrar';

  @override
  String get cloudPublicFailed => 'No se pudo crear el enlace privado';

  @override
  String get cloudShareLookupFailed =>
      'No se pudieron cargar los enlaces compartidos existentes. No se creó un enlace nuevo.';

  @override
  String get cloudFolderShareRefreshFailed =>
      'No se pudo confirmar la actualización de la carpeta. Su contenido compartido anterior puede seguir disponible.';

  @override
  String get cloudShareCreatedCopyUnconfirmed =>
      'Se creó el enlace, pero no se confirmó la copia. Vuelve a abrir las opciones de compartir para copiarlo o revocarlo.';

  @override
  String get cloudShareHistoryUnconfirmed =>
      'El enlace está guardado en este dispositivo, pero no se confirmó su registro de recuperación y sincronización. Vuelve a abrir las opciones de compartir para intentar guardarlo de nuevo.';

  @override
  String get cloudShareCleanupPending =>
      'Aún no se confirmó la limpieza de los registros locales del enlace. Se podrá reintentar durante una sincronización posterior.';

  @override
  String get cloudShareHostingPending =>
      'El enlace está guardado, pero este dispositivo aún no está listo para servirlo. No se ha verificado la disponibilidad desde otros dispositivos.';

  @override
  String get cloudShareHostingNeedsRefresh =>
      'El contenido guardado de la carpeta aún no se sirve mediante el enlace. Actualiza la carpeta compartida.';

  @override
  String get cloudShareHostingExpired =>
      'El enlace ha caducado. Revócalo y crea uno nuevo.';

  @override
  String get cloudPublicImport => 'Abrir un enlace privado';

  @override
  String get cloudPublicPasteHint => 'Pega un enlace xveil://cloud';

  @override
  String get cloudPublicOpenFailed =>
      'No se pudo abrir ni verificar el enlace privado';

  @override
  String get cloudSelect => 'Descargar automáticamente aquí';

  @override
  String get cloudUnselect => 'Dejar de descargar automáticamente aquí';

  @override
  String get cloudSelectHelp =>
      'Se aplica en el modo «Lo seleccionado». Desactivarlo no borra lo que ya se descargó.';

  @override
  String get cloudVerify => 'Verificar y reparar';

  @override
  String get cloudVerifyOk =>
      'Los archivos locales de la nube pasaron la verificación';

  @override
  String cloudVerifyFailed(String reason) {
    return 'No se pudieron verificar los archivos de la nube. $reason';
  }

  @override
  String get cloudManifestUnavailable =>
      'Los datos necesarios para verificar el archivo local faltan o están dañados.';

  @override
  String cloudRepairStarted(int count) {
    return 'Reparación solicitada para $count archivos dañados';
  }

  @override
  String get cloudDelete => 'Eliminar';

  @override
  String get cloudDeleteTitle => '¿Eliminar de tu nube?';

  @override
  String get cloudDeleteBody =>
      'El elemento desaparecerá de todos los dispositivos vinculados. Este dispositivo lo conserva en la papelera hasta que la vacíes.';

  @override
  String cloudStorageUpdateFailed(String reason) {
    return 'No se pudo actualizar el almacenamiento en la nube. $reason';
  }

  @override
  String get cloudTrash => 'Papelera';

  @override
  String get cloudTrashEmptyState => 'La papelera está vacía';

  @override
  String get cloudTrashHint =>
      'Los elementos eliminados siguen en este dispositivo hasta que se vacía la papelera. Los demás dispositivos ya los ven como eliminados.';

  @override
  String get cloudTrashRestore => 'Restaurar';

  @override
  String get cloudTrashDeleteForever => 'Eliminar para siempre';

  @override
  String get cloudTrashEmptyAction => 'Vaciar la papelera';

  @override
  String cloudTrashRestored(String name) {
    return '«$name» restaurado';
  }

  @override
  String get cloudTrashEmptied => 'Papelera vaciada';

  @override
  String get cloudSharedEmpty =>
      'Todavía no hay archivos en esta carpeta compartida';

  @override
  String get cloudSharedAddFile => 'Añadir un archivo de tu nube';

  @override
  String get cloudSharedAddEmpty =>
      'No hay archivos locales de la nube que compartir';

  @override
  String get cloudSharedFetch => 'Descargar';

  @override
  String get cloudSharedFetchFailed => 'No se pudo descargar el archivo';

  @override
  String get cloudPublicDirPublish => 'Publicar con mi apodo';

  @override
  String get cloudPublicDirWarning =>
      'Cualquiera que conozca tu apodo verá esta carpeta y sabrá que es tuya. Esto es público y queda ligado a tu identidad, a diferencia de un enlace de un solo uso. Los archivos nuevos que añadas a la carpeta también quedarán a la vista.';

  @override
  String get cloudPublicDirConfirm => 'Publicar públicamente';

  @override
  String get cloudPublicDirPublished => 'Carpeta publicada con tu apodo';

  @override
  String get cloudPublicDirFailed => 'No se pudo publicar el directorio';

  @override
  String get cloudPublicDirOpen => 'Abrir un directorio público';

  @override
  String get cloudPublicDirNicknameHint => 'apodo';

  @override
  String get cloudPublicDirResolve => 'Abrir';

  @override
  String get cloudPublicDirNotFound =>
      'No hay ningún directorio público con ese apodo';

  @override
  String get cloudPublicDirUnpublish => 'Dejar de publicar';

  @override
  String get cloudPublicDirUnpublished => 'Directorio despublicado';

  @override
  String get cloudPublicDirStateUnavailable =>
      'No se pudo leer el directorio público guardado. No se escribió un nuevo estado de publicación.';

  @override
  String get cloudPublicDirWithdrawPending =>
      'La retirada del directorio público aún no se ha confirmado. Inténtalo de nuevo antes de borrar la carpeta.';

  @override
  String get cloudPublicDirPublishPending =>
      'La publicación aún está pendiente de confirmación. El enlace está guardado y la aplicación volverá a intentarlo.';

  @override
  String get cloudPublicDirCleanupPending =>
      'Aún no se ha confirmado la retirada del enlace anterior del directorio. La aplicación volverá a intentarlo.';

  @override
  String get cloudNewFolder => 'Carpeta nueva';

  @override
  String get cloudFolderNameHint => 'Nombre de la carpeta';

  @override
  String get cloudFolderCreate => 'Crear';

  @override
  String get cloudFolderRename => 'Cambiar el nombre de la carpeta';

  @override
  String get cloudFolderDelete => 'Eliminar la carpeta';

  @override
  String cloudFolderDeleteTitle(String name) {
    return '¿Eliminar la carpeta «$name»?';
  }

  @override
  String get cloudFolderDeleteBody =>
      'Todo lo que hay dentro sube a la carpeta más cercana que quede. No se elimina nada de tu nube.';

  @override
  String get cloudMoveFolder => 'Mover la carpeta';

  @override
  String get cloudStorageRoot => 'Almacenamiento';

  @override
  String get cloudFolderShare => 'Compartir el enlace de la carpeta';

  @override
  String get cloudFolderShareCreated => 'Enlace de la carpeta copiado';

  @override
  String get cloudFolderShareEmpty =>
      'Esta carpeta todavía no tiene archivos descargados que compartir';

  @override
  String get cloudFolderShareFailed =>
      'No se pudo crear el enlace de la carpeta';

  @override
  String get cloudFolderShareExisting => 'Enlace de la carpeta';

  @override
  String get cloudFolderShareRevoke => 'Revocar el enlace';

  @override
  String get cloudFolderShareRevoked => 'Enlace de la carpeta revocado';

  @override
  String get cloudFolderShareRefresh => 'Actualizar el contenido compartido';

  @override
  String get cloudFolderShareRefreshed => 'Carpeta compartida actualizada';

  @override
  String get cloudFolderOpen => 'Abrir un enlace de carpeta';

  @override
  String get cloudFolderOpenHint => 'Pega un enlace de carpeta xveil://cloud';

  @override
  String get cloudFolderOpenTitle => 'Carpeta compartida';

  @override
  String get cloudFolderOpenFailed =>
      'No se pudo abrir el enlace de la carpeta';

  @override
  String get cloudFolderFileDownload => 'Descargar';

  @override
  String get cloudFolderFileDownloaded => 'Guardado en tu nube';

  @override
  String get cloudFolderFileFailed => 'No se pudo descargar el archivo';

  @override
  String get cloudFolderEmpty => 'Esta carpeta está vacía';

  @override
  String cloudFolderItems(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count elementos',
      one: '1 elemento',
      zero: 'vacía',
    );
    return '$_temp0';
  }

  @override
  String get cloudMoveToFolder => 'Mover a una carpeta';

  @override
  String get cloudMoveToRoot => 'Raíz del almacenamiento';

  @override
  String get cloudFolderMoved => 'Documento movido';

  @override
  String get cloudRename => 'Cambiar el nombre';

  @override
  String get cloudRenameHint => 'Nombre del archivo';

  @override
  String get cloudSearch => 'Buscar';

  @override
  String get cloudSearchHint => 'Buscar en el almacenamiento';

  @override
  String get cloudSearchEmpty => 'No se encontró nada';

  @override
  String get cloudSettings => 'Ajustes de la nube';

  @override
  String get cloudSyncRouteHint =>
      'El contenido de los archivos y las notas requiere una conexión directa o un relé de Veil. Nostr ayuda a los dispositivos vinculados a encontrarse. Para comprobar la conexión, abre el menú del otro dispositivo.';

  @override
  String get cloudSort => 'Ordenar';

  @override
  String get cloudSortByName => 'Por nombre';

  @override
  String get cloudSortByDate => 'Por fecha';

  @override
  String get cloudSortBySize => 'Por tamaño';

  @override
  String cloudSelectedCount(int count) {
    return '$count seleccionados';
  }

  @override
  String cloudBulkDeleteTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count elementos',
      one: '1 elemento',
    );
    return '¿Eliminar $_temp0 de tu nube?';
  }

  @override
  String get cloudFolderEmptyHint =>
      'Las notas y los archivos que crees aquí se quedarán en esta carpeta.';

  @override
  String get cloudSingleCopy => 'copia única';

  @override
  String get cloudNoteNew => 'Nota nueva';

  @override
  String get cloudNoteEdit => 'Editar la nota';

  @override
  String get cloudNoteTitleHint => 'Título';

  @override
  String get cloudNotePreview => 'Vista previa';

  @override
  String get cloudNoteEditAction => 'Editar';

  @override
  String get cloudNoteBodyHint => 'Escribe una nota privada…';

  @override
  String get cloudNoteSave => 'Guardar';

  @override
  String get cloudNoteDiscardTitle => '¿Descartar los cambios?';

  @override
  String get cloudNoteDiscardBody =>
      'Se perderán los cambios que no hayas guardado en esta nota.';

  @override
  String get cloudNoteDiscard => 'Descartar los cambios';

  @override
  String get cloudNoteLoadFailed => 'No se pudo cargar ni verificar la nota';

  @override
  String get cloudNoteSaveFailed => 'No se pudo guardar la nota';

  @override
  String get cloudNoteTitleRequired => 'Escribe un título';

  @override
  String get cloudNoteTooLarge => 'La nota es demasiado grande (máximo 1 MiB)';

  @override
  String get cloudNoteConflictTitle => 'Esta nota cambió en otro dispositivo';

  @override
  String get cloudNoteConflictBody =>
      'Revisa la versión actual de la nube y combínala con tu borrador antes de guardar.';

  @override
  String get cloudNoteRemoteVersion => 'Versión actual de la nube';

  @override
  String get cloudNoteYourDraft => 'Tu borrador combinado';

  @override
  String get cloudNoteUseRemote => 'Usar la versión de la nube';

  @override
  String get cloudNoteSaveMerged => 'Guardar la versión combinada';

  @override
  String cloudNoteBranches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count versiones sin conexión conservadas',
      one: '1 versión conservada',
    );
    return '$_temp0';
  }

  @override
  String get cloudNoteReviewBranches => 'Revisar las versiones';

  @override
  String cloudNoteVersion(int number) {
    return 'Versión conservada $number';
  }

  @override
  String get cloudNoteBranchesUnavailable =>
      'Descarga todas las versiones conservadas antes de combinar';

  @override
  String get cloudNoteMergeReady =>
      'Combinación preparada: guarda la nota para resolver todas las versiones';

  @override
  String get cloudAttachment => 'Adjunto';

  @override
  String get cloudAttachmentMissing => 'Adjunto no disponible';

  @override
  String get cloudAttachmentGone => 'Este adjunto ya no está en tu nube';

  @override
  String get cloudAttachmentInsert => 'Adjuntar un archivo';

  @override
  String get cloudAttachmentPick => 'Adjuntar desde tu nube';

  @override
  String get cloudAttachmentUpload => 'Subir un archivo nuevo…';

  @override
  String get cloudAttachmentEmpty =>
      'Todavía no hay nada en tu nube que adjuntar';

  @override
  String get cloudAttachmentFetched => 'Adjunto descargado en este dispositivo';

  @override
  String get cloudAttachmentFetchFailed => 'No se pudo descargar el adjunto';

  @override
  String get settingsCatAccount => 'Identidades y cuenta';

  @override
  String get settingsCatAccountHint => 'Perfil, dispositivos y recuperación';

  @override
  String get spaceCallsTitle => 'Valores del espacio';

  @override
  String get identityCallsInherit => 'Usar valores del espacio';

  @override
  String get identityCallsTitle => 'Llamadas entrantes de esta identidad';

  @override
  String get identityCallsDirect => 'Llamadas individuales';

  @override
  String get identityCallsDirectHint =>
      'Si se desactiva, se rechazan las llamadas entrantes.';

  @override
  String get identityCallsGroup => 'Llamadas de grupo';

  @override
  String get identityCallsGroupHint =>
      'Puedes unirte manualmente aunque no suene la llamada.';

  @override
  String get identityCallsRetry =>
      'No se pudieron cargar los ajustes. Reintentar';

  @override
  String get identityCallsSaveFailed =>
      'No se guardaron los cambios. Se mantienen los ajustes anteriores.';

  @override
  String get settingsCatPrivacy => 'Privacidad';

  @override
  String get settingsCatPrivacyHint => 'Bloqueo, acceso rápido y llamadas';

  @override
  String get settingsCatChats => 'Chats y notificaciones';

  @override
  String get settingsCatChatsHint =>
      'Notificaciones, reacciones y actividad en segundo plano';

  @override
  String get settingsOpenDataFolder => 'Abrir ubicación de los archivos';

  @override
  String get settingsOpenDataFolderHint =>
      'Carpeta del perfil actual de xVeil en este equipo';

  @override
  String get settingsDataFolderError =>
      'No se pudo abrir la carpeta de datos de xVeil.';

  @override
  String get settingsCatData => 'Datos y almacenamiento';

  @override
  String get settingsCatDataHint => 'Archivos y espacio libre';

  @override
  String get settingsCatAppearanceHint => 'Temas, idioma y carpetas';

  @override
  String get searchHint => 'Buscar';

  @override
  String get searchMessagesSection => 'Mensajes';

  @override
  String get searchNoResults => 'Sin resultados';

  @override
  String get chatMsgPin => 'Fijar';

  @override
  String get chatMsgUnpin => 'Dejar de fijar';

  @override
  String get chatPinnedLabel => 'Mensaje fijado';

  @override
  String get savedMessages => 'Mensajes guardados';

  @override
  String get savedNoteHint => 'Nota para mí…';

  @override
  String get chatFormatTooltip => 'Formato';

  @override
  String get chatFormatBold => 'Negrita';

  @override
  String get chatFormatItalic => 'Cursiva';

  @override
  String get chatFormatUnderline => 'Subrayado';

  @override
  String get chatFormatStrike => 'Tachado';

  @override
  String get chatFormatCode => 'Código';

  @override
  String get chatFormatSpoiler => 'Spoiler';

  @override
  String get chatFormatQuote => 'Cita';

  @override
  String get chatLinkCopied => 'Enlace copiado';

  @override
  String get chatCodeCopied => 'Código copiado';

  @override
  String get linkDialogTitle => '¿Abrir el enlace?';

  @override
  String get linkOpen => 'Abrir';

  @override
  String get linkCopy => 'Copiar';

  @override
  String get clipboardCopyUnconfirmed =>
      'No se pudo confirmar la copia al portapapeles. Inténtalo de nuevo.';

  @override
  String get chatLinkInviteTitle => 'Invitación de contacto';

  @override
  String get chatLinkInviteAction => 'Añadir contacto';

  @override
  String get chatLinkPeersTitle => 'Nodos de entrada a la red';

  @override
  String get chatLinkPeersAction => 'Añadir nodos';

  @override
  String get chatLinkDeviceTitle => 'Vinculación de dispositivo';

  @override
  String get chatLinkDeviceBody =>
      'Este enlace vincula un dispositivo a una identidad. No se aplica desde un chat: abre Dispositivos y pégalo allí tú mismo.';

  @override
  String get chatLinkDeviceAction => 'Abrir Dispositivos';

  @override
  String get chatLinkProxyTitle => 'Salida compartida';

  @override
  String get chatLinkProxyAction => 'Añadir salida';

  @override
  String get chatLinkProxyBody =>
      'El tráfico que enrutes por esta salida le es visible: sabe adónde vas, aunque no quién eres. Añádela solo si confías en quien la opera.';

  @override
  String chatLinkProxyAdded(Object name) {
    return 'Salida añadida: $name';
  }

  @override
  String get chatLinkProxyKnown => 'Esa salida ya está en tu lista';

  @override
  String get linkOpenFailed => 'No se pudo abrir el enlace';

  @override
  String get p2pSelectedTitle => 'Contactos seleccionados';

  @override
  String get p2pSelectedHint =>
      'Contactos con conexión P2P directa permitida bajo la política «Solo los seleccionados». Actívalo para concedérsela; desactivado, se sigue la política general.';

  @override
  String get p2pSelectedEmpty => 'Todavía no hay contactos aceptados';

  @override
  String get trayShow => 'Mostrar';

  @override
  String get trayHide => 'Ocultar';

  @override
  String get trayIdentities => 'Identidades';

  @override
  String get trayLock => 'Bloquear';

  @override
  String get trayQuit => 'Salir';

  @override
  String trayUnread(String count) {
    return '$count sin leer';
  }

  @override
  String get chatDeleteChatTitle => '¿Eliminar este chat?';

  @override
  String get chatDeleteChatBody =>
      'La conversación y todos sus mensajes se borran de este dispositivo. A la otra persona no se le avisa.';

  @override
  String get chatDeleteNotifyPeer => 'Avisar a la otra persona';

  @override
  String get chatDeletedByPeer =>
      'La otra persona eliminó este chat en su dispositivo';

  @override
  String get chatDisappearingTitle => 'Mensajes temporales';

  @override
  String get chatDisappearingSubtitle =>
      'Los mensajes de este chat se borran en AMBOS dispositivos al vencer el plazo. Cualquiera de los dos puede cambiarlo.';

  @override
  String get chatDisappearingOff => 'Desactivado';

  @override
  String get chatHideAfterReadTitle => 'Ocultar tras leer';

  @override
  String get chatHideAfterReadSubtitle =>
      'Se cuenta desde que CADA dispositivo mostró el mensaje por primera vez, así que los momentos difieren. El mensaje se oculta, no se borra, y un dispositivo puede no respetarlo: aquí no hay confirmaciones de lectura ni forma de imponerlo.';

  @override
  String chatDisappearingSetNotice(String window) {
    return 'Mensajes temporales: $window';
  }

  @override
  String chatHideAfterReadNotice(String window) {
    return 'Ocultar tras leer: $window';
  }

  @override
  String chatDisappearingAndHideNotice(String window, String readWindow) {
    return 'Mensajes temporales: $window · ocultar tras leer: $readWindow';
  }

  @override
  String get chatDisappearingOffNotice => 'Mensajes temporales desactivados';

  @override
  String chatDisappearingSeconds(int n) {
    return '$n s';
  }

  @override
  String chatDisappearingMinutes(int n) {
    return '$n min';
  }

  @override
  String chatDisappearingHours(int n) {
    return '$n h';
  }

  @override
  String chatDisappearingDays(int n) {
    return '$n d';
  }

  @override
  String get chatEditTitle => 'Editar el mensaje';

  @override
  String get chatEditSave => 'Guardar';

  @override
  String get chatDeleteTitle => '¿Eliminar el mensaje?';

  @override
  String get chatDeleteForMeBody =>
      'Se borra de forma permanente aquí y en tus otros dispositivos.';

  @override
  String get chatDeleteForEveryoneBody =>
      'Se borra aquí y se envía una petición de borrado a la otra persona, pero es posible que ya lo haya visto o copiado.';

  @override
  String get chatDeleteConfirm => 'Eliminar';

  @override
  String chatDeleteIncomplete(int count) {
    return 'No se pudo confirmar que se completaron $count eliminaciones. Es posible que las copias locales ya se hayan borrado y que falte la limpieza o sincronización.';
  }

  @override
  String get chatEditUnconfirmed =>
      'No se pudo confirmar que se guardó y encoló la edición. Comprueba el mensaje antes de intentarlo de nuevo.';

  @override
  String get chatEdited => 'editado';

  @override
  String get chatMenuRetention => 'Borrado automático';

  @override
  String get retentionUnlimited => 'Nunca';

  @override
  String get retention7 => 'Al cabo de 1 semana';

  @override
  String get retention30 => 'Al cabo de 1 mes';

  @override
  String get retention90 => 'Al cabo de 3 meses';

  @override
  String get retention365 => 'Al cabo de 1 año';

  @override
  String get retentionCustom => 'Personalizado…';

  @override
  String retentionCustomN(int days) {
    return 'Personalizado ($days días)';
  }

  @override
  String get retentionCustomTitle => 'Eliminar al cabo de (días)';

  @override
  String get retentionDaysSuffix => 'días';

  @override
  String get retentionApplied => 'Los mensajes más antiguos se eliminarán';

  @override
  String get chatMenuRename => 'Cambiar el nombre';

  @override
  String get chatRenameTitle => 'Nombre local';

  @override
  String get chatMenuPin => 'Fijar arriba';

  @override
  String get chatMenuUnpin => 'Dejar de fijar';

  @override
  String get chatMenuMute => 'Silenciar las notificaciones';

  @override
  String get chatMenuUnmute => 'Dejar de silenciar las notificaciones';

  @override
  String get notificationMuteModeTitle => '¿Qué debe seguir avisándote?';

  @override
  String get notificationMuteMentionsOnly => 'Solo las menciones';

  @override
  String get notificationMuteMentionsOnlyHint =>
      'Silencia los avisos de mensajes nuevos, pero avisa cuando te mencionen';

  @override
  String get notificationMuteNone => 'Nada';

  @override
  String get notificationMuteNoneHint =>
      'Silencia todos los avisos, también las menciones';

  @override
  String notificationMuteCurrentMentionsOnly(String until) {
    return 'Solo las menciones hasta el $until';
  }

  @override
  String notificationMuteCurrentNone(String until) {
    return 'Silenciado hasta el $until';
  }

  @override
  String get chatMenuMarkRead => 'Marcar como leído';

  @override
  String get chatMenuArchive => 'Archivar';

  @override
  String get chatMenuUnarchive => 'Desarchivar';

  @override
  String get chatsArchiveSection => 'Archivo';

  @override
  String get chatMenuFolders => 'Carpetas';

  @override
  String get chatsFolderAll => 'Todos';

  @override
  String get chatsFolderNew => 'Carpeta nueva';

  @override
  String get chatsFolderName => 'Nombre de la carpeta';

  @override
  String get chatsFolderRename => 'Cambiar el nombre de la carpeta';

  @override
  String get chatsFolderDelete => 'Eliminar la carpeta';

  @override
  String get chatsFolderUnnamed => 'Sin título';

  @override
  String get chatsFolderEmpty => 'No hay chats en esta carpeta';

  @override
  String get chatsFolderNoneYet => 'Todavía no hay carpetas';

  @override
  String get chatMsgRequestSignature => 'Pedir la firma';

  @override
  String get chatSignatureRequested => 'Firma solicitada';

  @override
  String get chatSignaturePending => 'Esperando la firma del autor';

  @override
  String get chatSignatureVerified => 'Autoría verificada';

  @override
  String get chatSignatureRefused => 'El autor se negó a firmar';

  @override
  String get chatSignatureFailed => 'La firma no se pudo verificar';

  @override
  String signatureAskTitle(String who) {
    return '$who te pide que confirmes que escribiste el mensaje de abajo';
  }

  @override
  String get signatureAskConfirm => 'Firmar';

  @override
  String get settingsSignaturePolicy => 'Solicitudes de firma';

  @override
  String get settingsSignaturePolicyHint =>
      'Qué responder cuando un contacto te pide demostrar que escribiste un mensaje';

  @override
  String get screenLockTitle => 'Bloqueado';

  @override
  String screenLockWait(int seconds) {
    return 'Demasiados intentos. Inténtalo de nuevo en $seconds s';
  }

  @override
  String get settingsScreenLock => 'Bloquear la pantalla en segundo plano';

  @override
  String get settingsScreenLockSaveFailed =>
      'No se pudo guardar el ajuste de bloqueo de pantalla. El ajuste anterior sigue activo.';

  @override
  String get settingsScreenLockHint =>
      'Vuelve a pedir la contraseña después de que la aplicación haya estado fuera de foco. Los mensajes siguen llegando y las notificaciones siguen funcionando: solo se tapa la pantalla.';

  @override
  String get screenLockOff => 'Desactivado';

  @override
  String get screenLockImmediately => 'De inmediato';

  @override
  String get screenLockOneMinute => 'Al cabo de 1 minuto';

  @override
  String get screenLockFiveMinutes => 'Al cabo de 5 minutos';

  @override
  String get screenLockFifteenMinutes => 'Al cabo de 15 minutos';

  @override
  String get settingsApiTitle => 'API de automatización';

  @override
  String get settingsApiHint =>
      'Desactivada. API REST local para bots y scripts (solo localhost)';

  @override
  String get settingsApiReadOnly => 'Solo lectura';

  @override
  String get settingsApiReadOnlyHint =>
      'Solo lecturas y eventos: las escrituras (enviar, llamar) se rechazan';

  @override
  String get settingsApiAddToken => 'Añadir token';

  @override
  String get settingsApiTokenName => 'Nombre del token (por ejemplo, bot)';

  @override
  String get settingsApiFileFolders => 'Carpetas permitidas';

  @override
  String get settingsApiFileFoldersHint =>
      'Este token solo puede enviar archivos desde estas carpetas. Sin ninguna, el envío de archivos locales se rechaza.';

  @override
  String get settingsApiFileFoldersNone =>
      'Sin carpetas: el envío de archivos locales está desactivado';

  @override
  String get settingsApiAddFolder => 'Añadir una carpeta';

  @override
  String get settingsApiRevoke => 'Revocar';

  @override
  String get settingsApiCopyToken => 'Copiar el token';

  @override
  String get settingsCommunication => 'Comunicación';

  @override
  String get settingsP2PPolicy => 'Política P2P';

  @override
  String get inviteYggShare => 'Incluir mi dirección de Yggdrasil';

  @override
  String get inviteYggShareHint =>
      'Quien tenga el código QR o el enlace verá tu dirección y podrá intentar conectarse directamente.';

  @override
  String get inviteYggConnect => '¿Conectar por Yggdrasil?';

  @override
  String get inviteYggConnectHint =>
      'El contacto verá tu dirección de Yggdrasil. Continúa solo si confías en el origen de la invitación. Mientras la solicitud siga pendiente, xVeil podrá volver a usar esta dirección durante siete días.';

  @override
  String get yggdrasilP2PDenied =>
      'Este perfil bloquea P2P. xVeil no comparte la dirección de Yggdrasil.';

  @override
  String get yggdrasilSystemReady =>
      'xVeil puede compartir la dirección de Yggdrasil del sistema con los contactos con permiso P2P. Todas las identidades de este nodo usan la misma dirección. No se ha comprobado si se puede conectar.';

  @override
  String get yggdrasilSystemUnavailable =>
      'No hay una dirección de Yggdrasil del sistema activa en xVeil. Comprueba el nodo del sistema y vuelve a abrir este perfil.';

  @override
  String get yggdrasilSystemRestart =>
      'Vuelve a abrir el perfil para cerrar el puerto de xVeil en la dirección de Yggdrasil del sistema y finalizar las conexiones actuales.';

  @override
  String get meshNeighbours => 'Pares de enrutamiento';

  @override
  String get meshAutomatic => 'Automático';

  @override
  String get meshOnly => 'Solo mis pares';

  @override
  String get meshMixed => 'Primero mis pares';

  @override
  String get meshDisclosure =>
      'Con Mainline DHT, cualquiera puede sugerir un par. Se recuerda la clave al conectar por primera vez. Los nodos DHT y los pares ven tu IP.';

  @override
  String get meshPrivate =>
      'Solo tus pares con claves fijadas, sin búsqueda pública. Reinicia xVeil después de guardar.';

  @override
  String get meshAddress =>
      'Hasta 8 direcciones TCP públicas, una por línea. Usa IPv4:puerto#clave con una clave pública hexadecimal de 64 caracteres en minúsculas.';

  @override
  String get meshInvalid =>
      'Comprueba la dirección, el puerto y la clave pública.';

  @override
  String get yggdrasilSystemOnly => 'Usar Yggdrasil del sistema';

  @override
  String get yggdrasilEmbeddedHint =>
      'El nodo integrado se inicia con este perfil si se permite P2P. El nodo vecino ve tu dirección IP. Los contactos autorizados ven la dirección Yggdrasil del perfil. Reinicia xVeil después de cambiar de modo.';

  @override
  String get yggdrasilConnected =>
      'Conexión establecida con un vecino de Yggdrasil. Si tu contacto reinicia su dispositivo, la reconexión puede tardar más de un minuto.';

  @override
  String get yggdrasilWaiting =>
      'xVeil reintenta automáticamente la conexión con el nodo vecino de Yggdrasil. La dirección del nodo no se envía hasta que se conecte.';

  @override
  String get yggdrasilStopped =>
      'El nodo integrado está detenido. Comprueba los permisos P2P y vuelve a abrir el perfil.';

  @override
  String get yggdrasilEmbeddedMissing =>
      'El nodo integrado no está disponible en esta versión. Puedes elegir Yggdrasil del sistema para compartir la dirección del nodo del sistema.';

  @override
  String get inviteYggUnavailable =>
      'Comprueba la invitación, Yggdrasil y los permisos P2P de este contacto.';

  @override
  String get yggdrasilHint =>
      'Requiere Yggdrasil en el sistema y permiso P2P. Los contactos con permiso P2P verán la dirección del nodo Yggdrasil. Las identidades de xVeil del mismo nodo comparten esa dirección. Reinicia xVeil tras cambiar esta opción.';

  @override
  String get yggdrasilError =>
      'No se pudo leer o guardar la configuración de Yggdrasil.';

  @override
  String get settingsP2PPolicyNotSaved =>
      'Aplicado por ahora, pero no se pudo guardar: volverá al reiniciar';

  @override
  String get settingsP2PPolicyHint =>
      'Permite el transporte directo para llamadas, contenido pesado, archivos e intercambio entre dispositivos cuando ambas partes lo consienten.';

  @override
  String get settingsP2PPolicyAnonymousHint =>
      'El P2P está desactivado mientras esta identidad usa enrutado anónimo.';

  @override
  String get p2pPolicyAllowAll => 'Permitir a todo el mundo';

  @override
  String get p2pPolicyContacts => 'Permitir a los contactos';

  @override
  String get p2pPolicySelected => 'Solo a los contactos seleccionados';

  @override
  String get p2pPolicyDenied => 'Denegar';

  @override
  String get signaturePolicyAsk => 'Preguntar cada vez';

  @override
  String get signaturePolicyAuto => 'Firmar automáticamente';

  @override
  String get signaturePolicyRefuse => 'Negarse siempre';

  @override
  String get settingsKeepNodeBackground =>
      'Seguir funcionando en segundo plano';

  @override
  String get settingsKeepNodeBackgroundHint =>
      'Recibe mensajes con la ventana cerrada. La sesión sigue en memoria y xVeil comprueba el acceso al volver a abrir la aplicación. Android muestra una notificación permanente y puede aumentar el consumo de batería.';

  @override
  String get settingsFolderPanel => 'Panel de carpetas';

  @override
  String get settingsFolderPanelHint =>
      'Dónde se muestran las carpetas de chats';

  @override
  String get folderPanelLeft => 'Cajón izquierdo';

  @override
  String get folderPanelRight => 'Cajón derecho';

  @override
  String get folderPanelTop => 'Barra superior';

  @override
  String get mute30m => '30 minutos';

  @override
  String get mute1h => '1 hora';

  @override
  String get mute8h => '8 horas';

  @override
  String get mute3d => '3 días';

  @override
  String get mute1w => '1 semana';

  @override
  String get mute1mo => '1 mes';

  @override
  String get muteForever => 'Hasta que vuelva a activarlo';

  @override
  String get muteCustom => 'Personalizado…';

  @override
  String get muteCustomTitle => '¿Cuánto tiempo lo silenciamos?';

  @override
  String get muteHoursSuffix => 'horas';

  @override
  String get chatMenuCommunicationSettings => 'Ajustes de comunicación';

  @override
  String get chatRouteTitle => 'Conexiones del chat';

  @override
  String get chatRouteRefresh => 'Volver a comprobar';

  @override
  String get chatRouteOffline =>
      'Sin red predeterminada. Las conexiones locales pueden funcionar.';

  @override
  String get chatRouteInternet => 'El sistema confirmó el acceso a internet.';

  @override
  String get chatRouteUnverified =>
      'El sistema no confirmó el acceso a internet en esta red.';

  @override
  String get chatRouteAttached =>
      'Red conectada. Se desconoce si hay acceso a internet.';

  @override
  String get chatRouteUnknown => 'Estado de la red desconocido.';

  @override
  String get chatRouteDirect => 'Conexión directa con este contacto.';

  @override
  String get chatRouteFilesDenied =>
      'Tus ajustes de P2P bloquean la transferencia directa de archivos en este chat.';

  @override
  String get chatRouteFilesUnknown =>
      'No se pudo comprobar el permiso P2P para la transferencia directa de archivos.';

  @override
  String get chatRouteYgg => 'Conexión directa por Yggdrasil.';

  @override
  String get chatRouteNoDirect => 'Sin conexión directa con este contacto.';

  @override
  String get chatRoutePeersUnknown =>
      'No se pudieron comprobar las conexiones directas ni los relés Veil.';

  @override
  String get chatRouteRelay => 'Conexión con un relé Veil.';

  @override
  String get chatRouteNoRelay => 'Sin conexión a relés Veil.';

  @override
  String get chatRouteRelayUnknown =>
      'Un nodo conectado no ha indicado si actúa como relé.';

  @override
  String get chatRouteNostrOff => 'Nostr está desactivado para este chat.';

  @override
  String get chatRouteNostrScope =>
      'Nostr permite enviar mensajes de texto privados, acuses e invitaciones a relés temporales. Las llamadas y las transferencias de archivos requieren otra conexión.';

  @override
  String get chatRouteGroupsOn =>
      'Has permitido enviar por Nostr mensajes de grupos y canales, solicitudes de adjuntos y avisos de disponibilidad. Tu contacto también debe activar esta opción. Los archivos se transfieren por separado.';

  @override
  String get chatRouteGroupsOff =>
      'Los mensajes de grupos y canales por Nostr están desactivados para este contacto.';

  @override
  String get chatRouteEndpointUnknown =>
      'No se pudo comprobar el permiso P2P para intercambiar direcciones por Nostr.';

  @override
  String get chatRouteEndpointsOn =>
      'Permites intercambiar direcciones por Nostr. La conexión directa requiere que ambos acepten P2P y que haya una dirección accesible.';

  @override
  String get chatRouteEndpointsOff =>
      'El intercambio de direcciones por Nostr está desactivado. Para una conexión directa se necesita otra forma de encontrar la dirección del contacto.';

  @override
  String get chatRouteNostrWaiting =>
      'Nostr configurado. No hubo respuesta satisfactoria en el último minuto.';

  @override
  String get chatRouteNostrRejected =>
      'Todos los relés de Nostr seleccionados rechazaron la última publicación. Revisa los ajustes de los relés en este chat.';

  @override
  String get chatRouteNostrPreparationFailed =>
      'xVeil no pudo preparar la última publicación para Nostr. No se envió a los relés.';

  @override
  String get chatRouteNostrUnconfirmed =>
      'Ningún relé de Nostr confirmó la última publicación. Los mensajes en cola se volverán a enviar automáticamente.';

  @override
  String get chatRouteNostrReply =>
      'Un relé Nostr respondió correctamente en el último minuto.';

  @override
  String get chatRouteNostrPausedDirect =>
      'Nostr está en pausa mientras haya una conexión directa con este contacto.';

  @override
  String get chatRouteNostrPausedRelay =>
      'Nostr está en pausa porque este chat solo lo permite cuando no hay relés de Veil conectados.';

  @override
  String get chatRouteNostrPausedUnknown =>
      'Nostr está en pausa hasta que xVeil pueda descartar que haya un relé de Veil conectado. Este chat no permite el uso en paralelo.';

  @override
  String get chatRouteNostrUnknown => 'No se pudo comprobar Nostr.';

  @override
  String get chatRouteNoPath =>
      'xVeil reintentará enviar los mensajes pendientes. Pide una invitación a un relé temporal a alguien de confianza.';

  @override
  String get chatRouteReceipt =>
      'Solo el destinatario confirma la entrega. xVeil reintentará enviar los mensajes pendientes.';

  @override
  String get deviceRouteTitle => 'Conexión de sincronización';

  @override
  String get deviceRouteDirect =>
      'Hay una conexión directa con este dispositivo.';

  @override
  String get deviceRouteAbsent =>
      'No hay conexión directa con este dispositivo.';

  @override
  String get deviceRouteOff =>
      'El intercambio de direcciones por Nostr está desactivado para este dispositivo.';

  @override
  String get deviceRouteUnverified =>
      'No se pudo confirmar el permiso para intercambiar direcciones con este dispositivo.';

  @override
  String get deviceRouteDenied =>
      'El intercambio de direcciones requiere permiso para P2P. Revisa los ajustes de privacidad.';

  @override
  String get deviceRouteMesh =>
      'Yggdrasil no está disponible. Comprueba la red. Si cambiaste los ajustes del nodo, vuelve a abrir el perfil.';

  @override
  String get deviceRoutePaused =>
      'El intercambio de direcciones por Nostr está en pausa porque una conexión existente tiene prioridad.';

  @override
  String get deviceRouteRejected =>
      'Los relés de Nostr rechazaron la última actualización de la dirección. Revisa los relés seleccionados para este dispositivo.';

  @override
  String get deviceRouteUnconfirmed =>
      'Ningún relé de Nostr confirmó la última actualización de la dirección de este dispositivo.';

  @override
  String get deviceRoutePreparationFailed =>
      'xVeil no pudo preparar la dirección firmada para publicarla en Nostr.';

  @override
  String get deviceRouteScope =>
      'Esta pareja solo puede usar Nostr para intercambiar direcciones firmadas. El contenido de archivos y notas requiere una conexión directa o una ruta por Veil. La conexión por sí sola no confirma la sincronización.';

  @override
  String get deviceRouteWaiting =>
      'No se detecta una ruta para el contenido de archivos y notas. Comprueba si el otro dispositivo está en línea.';

  @override
  String get nostrDeviceTitle => 'Direcciones de dispositivos por Nostr';

  @override
  String get nostrDeviceHelp =>
      'Activa P2P e Yggdrasil en ambos dispositivos. Crea un código en uno y pégalo en el otro. Añade al menos un relé wss:// común. Nostr solo transmite direcciones firmadas y cifradas. Los archivos y las notas se envían directamente.';

  @override
  String get nostrDevicePrivacy =>
      'Comparte el código por un canal seguro. Con él se pueden leer las direcciones de ambos dispositivos, incluidas las IP y los puertos. El relé ve tu IP, la hora y el tamaño de los eventos.';

  @override
  String get nostrDeviceCode => 'Código secreto del par';

  @override
  String get nostrDeviceAllow => 'Permitir intercambio de direcciones';

  @override
  String get nostrDeviceConflict =>
      'Este dispositivo ya tiene un chat de Nostr configurado. Elimina primero esa configuración en el chat.';

  @override
  String get nostrChatTitle => 'Conexión alternativa por Nostr';

  @override
  String get nostrChatNoCache =>
      'Los certificados del contacto han caducado o no se han podido confirmar. Conéctate directamente con tu contacto en Veil. xVeil intentará renovar los certificados automáticamente.';

  @override
  String get volTitle => 'Relé temporal';

  @override
  String get volReusable => 'Identidad reutilizable del relé';

  @override
  String get volSingle => 'Identidad de un solo uso · nuevo ID en cada inicio';

  @override
  String get volReuseHelp =>
      'La clave se guarda en el perfil cifrado de este dispositivo. Los próximos inicios serán más rápidos. Otros nodos podrán vincular tus sesiones y direcciones IP por el ID. Al desactivar esta opción se conserva la clave.';

  @override
  String get volCreate => 'Crear y usar';

  @override
  String get volRotate => 'Cambiar identidad del relé';

  @override
  String get volRotateHelp =>
      'El ID del relé cambiará. Envía una invitación nueva a quienes usaban la anterior. Si cancelas la preparación se conservará la clave anterior.';

  @override
  String get volSaveHelp =>
      'Conecta el dispositivo a la corriente. Crear la clave puede tardar más de 15 minutos. El relé seguirá apagado.';

  @override
  String get volSaved => 'ID guardado seleccionado. El relé está apagado.';

  @override
  String get volModeFailed => 'No se pudo leer el modo de identidad del relé.';

  @override
  String get volIdle => 'Usa una invitación o ayuda durante una interrupción.';

  @override
  String get volPrepare => 'Preparar con antelación';

  @override
  String get volPrepareHelp =>
      'Crear una identidad puede tardar más de 15 minutos. Conecta el dispositivo a la corriente para prepararla mientras Veil está disponible. El puerto permanece cerrado. La identidad se conserva en memoria hasta una hora o hasta que cierres el perfil.';

  @override
  String get volReady =>
      'Identidad lista para un solo uso. El relé está apagado.';

  @override
  String get volDiscard => 'Descartar identidad';

  @override
  String get volStarting => 'Iniciando el relé…';

  @override
  String get volPreparing =>
      'Creando una identidad para el relé. Si cancelas, el cálculo puede continuar hasta que termine la preparación.';

  @override
  String get volRunning =>
      'Relé activo. Comparte la invitación con ambos contactos.';

  @override
  String get volReturning =>
      'Relé habitual detectado. Se detendrá tras 30 segundos de conexión estable.';

  @override
  String get volStopping => 'Deteniendo…';

  @override
  String get volPower =>
      'Relé apagado. Conecta la alimentación y desactiva el ahorro de energía.';

  @override
  String get volRestored => 'Hay un relé habitual disponible.';

  @override
  String get volExpired => 'La sesión del relé ha terminado.';

  @override
  String get volFailed => 'Error. Comprueba la red e inténtalo de nuevo.';

  @override
  String get volStopFailed => 'No se confirmó la detención. Cierra xVeil.';

  @override
  String get volStop => 'Detener relé';

  @override
  String get volShare =>
      'Los destinatarios necesitan acceso a esta dirección. El portapapeles se vaciará por completo 45 segundos después de copiar.';

  @override
  String get volHandover => 'Enlazar los relés cuando vuelva el servicio';

  @override
  String get volHandoverHelp =>
      'Solo para esta sesión. El relé temporal se conectará a un relé habitual que vuelva a estar disponible para reenviar mensajes. Ese relé verá tu IP y el ID del relé.';

  @override
  String get volHost =>
      'Elige una IP accesible. Los participantes la verán. Requiere alimentación externa. Hasta 8 sesiones. Límite medio de 1024 kbit/s por sentido, sin contar el tráfico de control. Puede haber picos breves. Ofrece DHT de Veil sin almacenar correo ni dar salida a internet.';

  @override
  String get volNoAddress =>
      'No hay dirección disponible. Vuelve a abrir la sección.';

  @override
  String get volStart => 'Activar hasta 15 minutos';

  @override
  String get volTrust =>
      'Usa solo invitaciones de confianza. Verifica la IP y el ID. El relé verá tu IP. Puede haber reintentos hasta reiniciar el nodo.';

  @override
  String get volLink => 'Invitación del relé';

  @override
  String get volInvalid => 'Invitación no válida';

  @override
  String get volBridge => 'Enlazar dos relés temporales';

  @override
  String get volBridgeHelp =>
      'Si cada grupo tiene su propio relé, enlázalos desde un solo lado. El otro relé verá tu IP y el ID del relé. Tu relé podrá reintentar la conexión con este único destino hasta que se detenga.';

  @override
  String get volBridgeRegistered =>
      'Tu relé registró la invitación. Comprueba la entrega al otro grupo.';

  @override
  String get volJoin => 'Conectar a este relé';

  @override
  String get volFind => 'Buscar el relé del contacto';

  @override
  String get volSend => 'Enviar la dirección de mi relé al contacto';

  @override
  String get volDisclosure =>
      'El contacto verá tu IP y el ID del relé. La invitación caduca al final de la sesión, en 15 minutos como máximo. Los relés Nostr pueden conservar la copia cifrada más tiempo.';

  @override
  String get volSent =>
      'Nostr aceptó la invitación cifrada. Pide al contacto que busque el relé aquí.';

  @override
  String get volNone =>
      'No se encontró una invitación válida. Revisa los ajustes de Nostr o vuelve a buscar.';

  @override
  String get volCheck =>
      'Verifica la IP y el ID antes de conectar. El relé verá tu IP. Tu nodo puede reintentar hasta que se reinicie.';

  @override
  String get volUnreachable =>
      'Comparte una invitación directa desde los ajustes del relé temporal y espera a que se conecte otra identidad.';

  @override
  String get volConnected => 'Conectado al relé temporal verificado.';

  @override
  String get volPending =>
      'Conexión sin confirmar. El nodo puede reintentar hasta que se reinicie.';

  @override
  String get nostrChatHelp =>
      'Mientras Veil esté disponible, crea un código y compártelo con tu contacto en un chat seguro. Guarda el mismo código y al menos un relé común en ambos dispositivos. Se necesitan certificados de contacto vigentes.';

  @override
  String get nostrChatGroups => 'Grupos y comunidades por Nostr';

  @override
  String get nostrChatGroupsHelp =>
      'Actívalo en ambos dispositivos. Los relés transmiten actualizaciones de grupos y canales, solicitudes de archivos y avisos de disponibilidad. Entre tus dispositivos vinculados también transmiten metadatos de la nube. Estos datos se cifran. Los relés ven el tamaño y la hora del intercambio. Los archivos se transfieren por separado. Para recibir respuestas, xVeil puede mantener abierta una conexión adicional con cada relé durante un máximo de 30 segundos.';

  @override
  String get nostrChatEndpoints => 'Acordar P2P por Nostr';

  @override
  String get nostrChatEndpointsHelp =>
      'Permite P2P y activa esta opción en ambos dispositivos. Tu contacto podrá conocer tus direcciones IP y puertos. El relé recibe una oferta cifrada. Se requiere una dirección accesible. Si se permite el intercambio de direcciones, xVeil puede mantener una conexión con cada relé seleccionado entre consultas para recibir solicitudes de dirección.';

  @override
  String get nostrChatAlongside =>
      'Usar Nostr aunque haya relés de Veil disponibles';

  @override
  String get nostrChatAlongsideHelp =>
      'Activad esta opción en ambos dispositivos si hay relés de Veil disponibles pero los mensajes no llegan. Mientras no haya conexión directa con el contacto, xVeil también enviará y recibirá mensajes por Nostr.';

  @override
  String get nostrChatPrivacy =>
      'Al usar Nostr, los relés elegidos verán tu IP, el horario, el tamaño y la etiqueta del chat. Pueden conservar datos cifrados. El código incluye los ID de ambos participantes.';

  @override
  String get nostrChatCode => 'Código del chat';

  @override
  String get nostrChatCreate => 'Crear código';

  @override
  String get nostrChatRelays =>
      'Hasta cuatro direcciones wss://, una por línea';

  @override
  String get nostrChatError =>
      'No se pudo guardar la configuración. Comprueba el código, las direcciones de los relés y el espacio disponible.';

  @override
  String get chatMenuP2P => 'Conexión P2P';

  @override
  String get contactP2PFollowGlobal => 'Seguir la política general';

  @override
  String get contactP2PAllow => 'Permitir';

  @override
  String get contactP2PDeny => 'Denegar';

  @override
  String get contactP2PHint =>
      'Permitir hace que los mensajes y las llamadas con este contacto tomen una ruta directa: mucho más rápido, y le muestra tu dirección IP. Cualquier otra opción mantiene la conversación por la ruta de relés. Los mensajes se entregan igualmente.';

  @override
  String get chatMenuAllowPeerDelete =>
      'Dejar que este contacto borre en mi dispositivo';

  @override
  String get chatMenuAllowPeerDeleteHint =>
      'Cuando está activado, su retirada elimina también tu copia de ese mensaje. Borrar un chat entero es un ajuste aparte.';

  @override
  String get chatMenuUnblock => 'Desbloquear';

  @override
  String get chatMenuClearHistory => 'Limpiar el historial';

  @override
  String get chatMenuDeleteConversation => 'Eliminar la conversación';

  @override
  String get chatClearHistoryTitle => '¿Limpiar el historial?';

  @override
  String get chatClearHistoryBody =>
      'Todos los mensajes de este chat se borran aquí y en tus otros dispositivos, y se pide a la otra persona que borre su copia. El contacto se mantiene, así que puedes seguir escribiéndole.';

  @override
  String get chatClearHistoryConfirm => 'Limpiar';

  @override
  String get chatMsgInfo => 'Información del mensaje';

  @override
  String get chatMsgHistory => 'Historial de ediciones';

  @override
  String get chatHistoryEmpty => 'No hay versiones anteriores';

  @override
  String get chatHistoryOriginal => 'Original';

  @override
  String get chatHistoryEdited => 'Editado';

  @override
  String get msgInfoId => 'ID';

  @override
  String get msgInfoTime => 'Hora';

  @override
  String get msgInfoClaimedSentAt => 'Reloj del remitente (sin verificar)';

  @override
  String get msgInfoReceivedAt => 'Recibido en este dispositivo';

  @override
  String get msgInfoDirection => 'Dirección';

  @override
  String get msgInfoStatus => 'Estado';

  @override
  String get msgInfoFile => 'Archivo';

  @override
  String get msgInfoSize => 'Tamaño';

  @override
  String get msgInfoAuthor => 'Autor';

  @override
  String get msgInfoSeq => 'Secuencia';

  @override
  String get msgInfoEdited => 'Editado';

  @override
  String get msgInfoYes => 'Sí';

  @override
  String get chatMsgCopyMeta => 'Copiar con los metadatos';

  @override
  String get chatMsgReply => 'Responder';

  @override
  String get chatMsgForward => 'Reenviar';

  @override
  String get chatMsgSelect => 'Seleccionar';

  @override
  String get chatMsgDelete => 'Eliminar';

  @override
  String get chatMsgDeleteTitle => '¿Eliminar los mensajes?';

  @override
  String get chatReplyingTo => 'Respondiendo a';

  @override
  String get chatQuoteUnavailable => 'Mensaje citado';

  @override
  String get chatFileLabel => 'Archivo';

  @override
  String get chatForwarded => 'Reenviado';

  @override
  String chatForwardResult(int retained, int total, int unconfirmed) {
    return 'Se guardaron $retained de $total en el chat de destino. Envíos a la red sin confirmar: $unconfirmed.';
  }

  @override
  String get chatForwardPrepareFailed =>
      'No se pudo preparar el reenvío. No se reenvió nada.';

  @override
  String get chatYou => 'tú';

  @override
  String chatForwardedFrom(String name) {
    return 'Reenviado de $name';
  }

  @override
  String get chatForwardTo => 'Reenviar a';

  @override
  String chatMsgDeleteSelectedBody(int count) {
    return '¿Eliminar $count mensaje(s) seleccionado(s)?';
  }

  @override
  String get dirIncoming => 'Recibido';

  @override
  String get dirOutgoing => 'Enviado';

  @override
  String get msgStatusSending => 'Enviando…';

  @override
  String get msgStatusSent => 'Enviado';

  @override
  String get msgStatusDelivered => 'Entregado';

  @override
  String get msgStatusFailed => 'Falló';

  @override
  String get identityPickerTitle => 'Elige una identidad';

  @override
  String get identityPickerSubtitle =>
      'Esta caja fuerte contiene varias identidades: elige con cuál actuar.';

  @override
  String get networkTitle => 'Red superpuesta';

  @override
  String get networkMeteredEconomyTitle =>
      'Ahorrar datos en redes de uso medido';

  @override
  String get networkMeteredEconomyDescription =>
      'Detiene la búsqueda adicional en segundo plano cuando tres relés pueden recibir datos para ti. Desactiva esta opción para usar la búsqueda normal.';

  @override
  String get reachOffline => 'Sin conexión a otros nodos Veil';

  @override
  String get reachCannotBeReached =>
      'Conectado · Las invitaciones pueden tardar en llegar';

  @override
  String get localIpcFailureTitle => 'Conexión con el nodo local interrumpida';

  @override
  String get localIpcFailureDetail =>
      'Los nodos de la red pueden seguir conectados, pero uno o varios canales locales de la aplicación no están disponibles.';

  @override
  String get localIpcRecover => 'Reconectar nodo local';

  @override
  String get localIpcRecoverConfirm =>
      'Reiniciar el nodo local puede interrumpir llamadas y transferencias activas. Se conservan los mensajes y archivos guardados.';

  @override
  String get localIpcRecoveryFailed =>
      'No se pudo reconectar el nodo local. Inténtalo más tarde.';

  @override
  String get localIpcChat => 'Chats';

  @override
  String get localIpcCalls => 'Señalización de llamadas';

  @override
  String get localIpcMailbox => 'Buzón sin conexión';

  @override
  String get localIpcCloud => 'Acceso a la nube';

  @override
  String get localIpcMedia => 'Audio y vídeo';

  @override
  String get localIpcSibling => 'Sincronización de dispositivos';

  @override
  String get localIpcIdle => 'tiempo de inactividad agotado';

  @override
  String get localIpcCapacity =>
      'límite de flujos directos alcanzado; se usa otro método de transferencia';

  @override
  String get localIpcFiles => 'Transferencia de archivos';

  @override
  String get localIpcEof => 'canal local cerrado';

  @override
  String get localIpcIo => 'error local de E/S';

  @override
  String get localIpcProtocol => 'error de protocolo local';

  @override
  String get localIpcWriter => 'emisor local detenido';

  @override
  String get localIpcQueue => 'la cola local rechazó datos fiables';

  @override
  String get reachNodeDown =>
      'El nodo no está en marcha: toca para ver por qué';

  @override
  String get reachNoRoute =>
      'No hay forma de entrar en la red: toca para elegir una';

  @override
  String get networkStatusConnected => 'Conectado';

  @override
  String get networkStatusConnecting => 'Conectando…';

  @override
  String get networkStatusOffline => 'Sin conexión';

  @override
  String networkPeers(int count) {
    return '$count pares';
  }

  @override
  String get settingsTitle => 'Ajustes';

  @override
  String get settingsStorage => 'Almacenamiento y espacios';

  @override
  String get settingsStorageCompact => 'Compactar el almacenamiento';

  @override
  String get settingsStorageCompactBody =>
      'Recupera espacio sin usar; la aplicación se reabrirá. La compactación conserva solo las identidades cuyas contraseñas le des, así que el siguiente paso te pide nombrar cada una de este contenedor. Lo que no se nombre se descarta.';

  @override
  String settingsStorageReclaimable(String size) {
    return 'Se pueden recuperar $size compactándolo';
  }

  @override
  String settingsStorageBloatTitle(String size) {
    return 'Compactar liberaría unos $size';
  }

  @override
  String get settingsStorageBloatBody =>
      'La mayor parte de este archivo es relleno que dejaron escrituras anteriores: es normal en este almacenamiento, pero nunca se encoge solo. Compáctalo cuando te venga bien.';

  @override
  String get settingsStorageCompactDone => 'Recuperado';

  @override
  String get settingsStorageCompactFailed =>
      'No se pudo compactar el almacenamiento';

  @override
  String get settingsStorageCompactRepairIncomplete =>
      'El almacenamiento no se compactó porque no se pudieron verificar las identidades ni actualizar su lista. El almacenamiento original no ha cambiado. Inténtelo de nuevo.';

  @override
  String get settingsStorageAutoCompact =>
      'Compactar automáticamente al desbloquear';

  @override
  String get settingsStorageAutoCompactBody =>
      'Compacta automáticamente cuando el contenedor se infla. Conserva solo la identidad con la que desbloqueas, así que actívalo solo mientras sea la única aquí: si se añade otra, esto se desactiva solo.';

  @override
  String get settingsStorageAutoCompactConfirmTitle =>
      '¿Vive aquí solo esta identidad?';

  @override
  String get settingsStorageAutoCompactConfirmBody =>
      'La compactación automática reescribe el contenedor conservando solo la identidad con la que desbloqueaste. Todo lo demás que contenga —una segunda identidad, un maestro señuelo, un espacio abierto con otra contraseña— se elimina en esa reescritura, sin preguntar y sin vuelta atrás.\n\nLa aplicación no puede comprobarlo: un contenedor negable está hecho para no ver aquello cuya contraseña no le han dado. Solo tú lo sabes.';

  @override
  String get settingsStorageAutoCompactConfirmAction => 'Es la única — activar';

  @override
  String get settingsCompactOffer => 'Ofrecer compactar';

  @override
  String get settingsCompactOfferHint =>
      'Avisa cuando gran parte del contenedor es relleno muerto y ofrece recuperarlo. La oferta pide antes la contraseña de cada identidad, así que no se pierde nada oculto.';

  @override
  String get settingsCompactOfferPeriod => 'Preguntar no más a menudo que';

  @override
  String get settingsCompactOfferThreshold => 'Solo si se recuperaría al menos';

  @override
  String get compactOfferTitle => '¿Recuperar espacio de almacenamiento?';

  @override
  String compactOfferBody(String now, String after) {
    return 'Este contenedor ocupa $now, y unos $after son datos vivos. Compactar lo reescribe sin el relleno muerto.';
  }

  @override
  String get compactOfferApprox =>
      'Al menos esto: las otras identidades del contenedor cuentan como muertas hasta que las abras abajo.';

  @override
  String get compactOfferPasswordsHint =>
      'Introduce la contraseña de CADA identidad de este contenedor. Lo que no se abra aquí, la compactación lo elimina.';

  @override
  String get compactOfferPassword => 'Contraseña de la identidad';

  @override
  String get compactOfferAdd => 'Abrir y conservar';

  @override
  String get compactOfferUnknown => 'Esa contraseña no abre nada aquí';

  @override
  String get compactOfferAlready => 'Ya está en la lista';

  @override
  String get compactOfferKeeping => 'Se conservarán';

  @override
  String compactOfferMasterOnly(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Las $count identidades que hay',
      one: 'La identidad que hay',
    );
    return 'Esta contraseña conserva solo este espacio. $_temp0 debajo tienen su propia contraseña: introduce cada una o se eliminarán.';
  }

  @override
  String get compactOfferStillNeeded => 'Aún por desbloquear, o se eliminarán:';

  @override
  String get compactOfferRun => 'Compactar ahora';

  @override
  String settingsCompactOfferDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count días',
      one: '1 día',
    );
    return '$_temp0';
  }

  @override
  String get settingsStorageLeanPadding => 'Ahorrar espacio de almacenamiento';

  @override
  String get settingsStorageLeanPaddingBody =>
      'Activado de forma predeterminada: las escrituras futuras usan menos relleno, así que el contenedor crece mucho menos. Desactívalo para enmascarar mejor los cambios de tamaño. Se aplica cuando la aplicación se reabre.';

  @override
  String get settingsStoragePasswordHint => 'Tu contraseña';

  @override
  String get settingsAppearance => 'Apariencia';

  @override
  String get settingsAbout => 'Acerca de';

  @override
  String chatSenderIdentity(String name) {
    return 'Envías como · $name';
  }

  @override
  String get settingsConnectionTitle => 'Conexión';

  @override
  String get settingsConnectionHint =>
      'Estado de la red, búsqueda de nodos y rutas';

  @override
  String get settingsLocalSection => 'En este dispositivo';

  @override
  String get settingsIdentitySection => 'Identidad seleccionada';

  @override
  String get settingsPeerPrivacy => 'Conexiones directas y firmas';

  @override
  String get settingsStorageTuning =>
      'Avisos de limpieza y relleno del contenedor';

  @override
  String get settingsAdvanced => 'Avanzado';

  @override
  String get settingsAdvancedHint => 'Nodos, rutas y diagnóstico';

  @override
  String get updateSectionTitle => 'Actualizaciones';

  @override
  String get desktopChannel => 'Actualizaciones de escritorio';

  @override
  String get desktopLauncher =>
      'Inicia xVeil con xveil-start para activar las actualizaciones automáticas.';

  @override
  String get desktopTrust =>
      'GitHub verá tu IP. Solo se instalan versiones firmadas por el desarrollador. Pulsa Actualizar para reiniciar.';

  @override
  String get desktopDht =>
      'Descargar archivos de pares por DHT pública (expone tu IP)';

  @override
  String get desktopAuto =>
      'Descargar automáticamente actualizaciones de GitHub';

  @override
  String get desktopRestart => 'Actualizar';

  @override
  String get desktopBusy =>
      'Finaliza llamadas y transferencias antes de reiniciar.';

  @override
  String get desktopPaused => 'Actualizaciones pausadas en modo anónimo';

  @override
  String get updateCheckSwitch => 'Buscar actualizaciones';

  @override
  String get updateCheckHint =>
      'Pregunta a github.com una vez al día si existe una versión más reciente. La petición le dice a GitHub que este dispositivo usa xVeil, y desde qué dirección.';

  @override
  String get updateCheckChoiceNotSaved =>
      'No se pudo guardar esta elección y volverá al estado anterior tras reiniciar.';

  @override
  String get updateCheckNow => 'Buscar ahora';

  @override
  String get updateChecking => 'Buscando…';

  @override
  String get updateUpToDate => 'Tienes la última versión';

  @override
  String get updateCouldNotCheck =>
      'No se pudo comprobar si hay actualizaciones';

  @override
  String updateAvailable(Object version) {
    return 'Versión $version disponible';
  }

  @override
  String get updateOpenRelease => 'Abrir la página de la versión';

  @override
  String get updateNotChecked => 'Aún no se ha comprobado';

  @override
  String get settingsLanguage => 'Idioma';

  @override
  String get settingsLockNow => 'Bloquear ahora';

  @override
  String get settingsSwitchIdentity => 'Cambiar de identidad';

  @override
  String get identitySelectionUnreadable =>
      'No se pudo leer el perfil de la identidad seleccionada. Inténtalo de nuevo.';

  @override
  String get identitySelectionDamaged =>
      'El perfil de la identidad seleccionada está dañado.';

  @override
  String get settingsAddIdentity => 'Añadir una identidad';

  @override
  String get settingsFiles => 'Archivos';

  @override
  String get settingsFilesHint =>
      'Límite de descarga automática y tipos bloqueados';

  @override
  String get fileSettingsTitle => 'Descargas de archivos';

  @override
  String get fileAutoLimit => 'Descargar automáticamente hasta';

  @override
  String get fileAutoLimitHint =>
      'Los archivos más grandes se ofrecen: tú decides si descargarlos.';

  @override
  String get fileAlwaysAsk => 'Preguntar siempre';

  @override
  String get fileBlockedTitle => 'Nunca descargar automáticamente estos tipos';

  @override
  String get fileBlockedHint =>
      'Estos siempre esperan a que los toques (por ejemplo, apk o exe), aunque sean pequeños.';

  @override
  String get fileAddType => 'Añadir un tipo';

  @override
  String get fileTypeHint => 'Extensión, por ejemplo apk';

  @override
  String get fileDownloadTitle => 'Descargar el archivo';

  @override
  String get fileSaveEncrypted => 'Almacenamiento cifrado';

  @override
  String get fileSaveEncryptedHint =>
      'Se guarda en la aplicación, cifrado en el disco';

  @override
  String get fileSavePlain => 'Guardar en el disco (sin cifrar)';

  @override
  String get fileSavePlainHint =>
      'Un archivo normal que tú eliges: no está protegido';

  @override
  String get fileSavePlainWarn =>
      'Este archivo se guardará SIN CIFRAR en el disco. Cualquiera con acceso al dispositivo podrá leerlo. ¿Continuar?';

  @override
  String get fileSavePlainConfirm => 'Guardar sin cifrar';

  @override
  String get fileLargeMode => 'Archivos grandes';

  @override
  String get fileLargeModeHint =>
      'Cuando descargas un archivo demasiado grande para el volumen oculto';

  @override
  String get fileLargeModeAsk => 'Preguntar cada vez';

  @override
  String get fileCustomSize => 'Personalizado…';

  @override
  String get fileSizeMb => 'Tamaño en MB';

  @override
  String get fileDownloading => 'Descargando';

  @override
  String get fileRequestingResend => 'Pidiendo el archivo al remitente…';

  @override
  String get fileResuming => 'Reanudando…';

  @override
  String get fileDownloadPaused => 'Descarga en pausa';

  @override
  String get fileDownloadResumeAction => 'Continuar la descarga';

  @override
  String get fileDownloadCancelSaveFailed =>
      'Se detuvo la descarga. No se pudo guardar la cancelación. La descarga puede reanudarse después de reiniciar.';

  @override
  String get fileGoneAskResend =>
      'El remitente ya no tiene este archivo: pídele que lo envíe otra vez.';

  @override
  String get addTabNew => 'Nueva';

  @override
  String get addTabExisting => 'Existente';

  @override
  String get addTabCertificate => 'Certificado';

  @override
  String get addExistingInfo =>
      'Usa la contraseña de la identidad en este dispositivo. Se conservarán sus chats y ajustes.';

  @override
  String get addSpaceLabel => 'Nombre en el espacio';

  @override
  String get addSpaceAttach => 'Añadir al espacio';

  @override
  String get addDifferentPasswords =>
      'Usa contraseñas distintas para la identidad y el espacio.';

  @override
  String get addIdentityTitle => 'Añadir una identidad';

  @override
  String get addIdentitySubtitle =>
      'Crea una identidad con su propia contraseña. La del espacio abre todas sus identidades.';

  @override
  String get addIdentityCurrentName => 'Nombre de tu identidad actual';

  @override
  String get addIdentityNewName => 'Nombre de la identidad nueva';

  @override
  String get addIdentityNewPassword => 'Contraseña de la identidad nueva';

  @override
  String get addIdentityMasterPassword => 'Contraseña del espacio';

  @override
  String get addIdentityMasterHint =>
      'Define una contraseña del espacio al añadir la primera identidad. Úsala al añadir otras. Debe ser distinta de las contraseñas de las identidades.';

  @override
  String get addIdentityCreate => 'Crear';

  @override
  String get addIdentityIncomplete => 'Rellena todos los campos.';

  @override
  String get addIdentityClash =>
      'No se pudo añadir la identidad. Revisa los nombres y las contraseñas de las identidades y el espacio.';

  @override
  String get addIdentityWorking => 'Añadiendo identidad…';

  @override
  String get addIdentityAnonymous => 'Enrutar de forma anónima';

  @override
  String get addIdentityAnonymousHint =>
      'Oculta la actividad de red de esta identidad a través de la red superpuesta de veil, para que no pueda vincularse con tus otras identidades. Más lento.';

  @override
  String get settingsKeepAllOnline => 'Mantener todas las identidades en línea';

  @override
  String get settingsKeepAllOnlineHint =>
      'Ejecuta a la vez el nodo de cada identidad, así cambiar es instantáneo y ninguna se queda sin conexión (opción predeterminada). Desactívalo para una desvinculación estricta: quien observe puede relacionar las identidades siempre activas por el dispositivo que comparten. Marca las identidades sensibles para que se enruten de forma anónima.';

  @override
  String get themeTitle => 'Apariencia';

  @override
  String get themeSubtitle => 'Elige un aspecto o trae el tuyo';

  @override
  String get themeBuiltIn => 'Incluidos con xVeil';

  @override
  String get themeYours => 'Tuyos';

  @override
  String get themeImport => 'Añadir un tema que te enviaron';

  @override
  String get themeImportHint => 'Pega el texto que empieza por xveil-theme:v1:';

  @override
  String get themeImportBad => 'Eso no es un tema de xVeil.';

  @override
  String get themeShare => 'Copiar este tema para compartirlo';

  @override
  String get themeShared =>
      'Copiado. Pégalo en un chat y llegará como un tema, listo para activar con un toque.';

  @override
  String get themeMake => 'Crear uno';

  @override
  String get themeMakeName => 'Nombre';

  @override
  String get themeMakeDark => 'Oscuro';

  @override
  String get themeMakeColour => 'Color';

  @override
  String get themeMakeSave => 'Usar este tema';

  @override
  String get themeMakeBackground => 'Fondo';

  @override
  String get themeMakeBackgroundFromSeed => 'Del color del tema';

  @override
  String get themeBackgroundSafety =>
      'Elige el fondo que quieras. El texto y las advertencias se desplazan lo justo para seguir siendo legibles sobre él: eso no lo decides tú ni quien te envíe un tema.';

  @override
  String get themeRemove => 'Quitar';

  @override
  String get themeSafety =>
      'Un tema elige un color y claro u oscuro, y nada más. No puede decidir cómo se ve una advertencia: los demás colores se derivan del tuyo, así que un tema de un desconocido puede hacer que la aplicación resulte extraña, pero no engañosa.';

  @override
  String get themeInChat => 'Un tema';

  @override
  String get themeInChatUse => 'Usar este tema';

  @override
  String get themeInChatInUse => 'En uso ahora';

  @override
  String get themeInChatSafety =>
      'Solo colores. Un tema no puede cambiar el aspecto de una advertencia.';

  @override
  String get themeInChatSampleTheirs => '¿Qué te parece?';

  @override
  String get themeInChatSampleMine => 'Así.';

  @override
  String get themeInChatSampleWarning => 'Una advertencia se ve así';

  @override
  String get avatarHelpTitle => 'Foto de perfil';

  @override
  String get settingsRecoverySaved =>
      'Certificado exportado en este dispositivo';

  @override
  String get settingsRecoveryCheck =>
      'Exportación del certificado sin confirmar';

  @override
  String get settingsRecoveryNeedsCopy =>
      'Las 24 palabras por sí solas no bastan';

  @override
  String get settingsRecoveryWords => 'Recuperación con 24 palabras';

  @override
  String get settingsRecoveryBackupNeeded =>
      'Se necesita una copia de seguridad';

  @override
  String get settingsRecoveryUnknown =>
      'No se pudo verificar el método de recuperación';

  @override
  String get batteryWarning => 'Consumo elevado de batería';

  @override
  String get batteryMining =>
      'Se desactivará la prueba de trabajo en segundo plano para esta identidad. El nodo se reiniciará y se desconectará brevemente.';

  @override
  String get batteryNickname =>
      'Se detendrá el cálculo del apodo. Para terminarlo, vuelve a iniciarlo en los ajustes del apodo.';

  @override
  String get batteryOptimize => 'Optimizar';

  @override
  String get batteryWaitForCall =>
      'Inténtalo de nuevo cuando termine la llamada.';

  @override
  String get batteryFailed =>
      'No se pudo desactivar el cálculo en segundo plano. Inténtalo de nuevo.';

  @override
  String get settingsMiningConfirm => '¿Activar los cálculos en segundo plano?';

  @override
  String get settingsMiningDetails =>
      'El dispositivo buscará una prueba de trabajo más fuerte para esta identidad. No hace falta para el uso habitual de xVeil ni garantiza una conexión más rápida.\n\nEl nodo se reiniciará. Los cálculos cargan el procesador y consumen más batería.';

  @override
  String get settingsMiningEnable => 'Activar';

  @override
  String get settingsRecoveryTitle => 'Restaurar esta identidad';

  @override
  String get settingsRecoveryByCertificate =>
      'Para restaurar esta identidad, conserva el certificado y, si es necesario, su código de recuperación o contraseña.';

  @override
  String get settingsRecoveryCertificateMissing =>
      'Este dispositivo no tiene constancia de que se haya guardado el certificado en un archivo. Si lo guardaste al crear la identidad o en otro dispositivo, comprueba que tienes el archivo y el código por separado. Si no tienes el archivo, guárdalo en Dispositivos.';

  @override
  String get settingsRecoveryBundleNoCopy =>
      'Tus 24 palabras abren la clave de esta identidad, pero no la reproducen: la mitad de esa clave existe solo dentro de este dispositivo. Exporta un certificado de recuperación para tener una copia que sí lo haga.';

  @override
  String get settingsRecoveryPhraseOnly =>
      'Esta identidad procede de tus 24 palabras, y esas palabras la restauran exactamente.';

  @override
  String get settingsRecoveryNothing =>
      'Nada fuera de este dispositivo restaura esta identidad. Guarda un archivo con la identidad dentro, o exporta un certificado de recuperación.';

  @override
  String get settingsRecoveryUnavailable =>
      'No se han podido verificar los datos de recuperación de esta identidad. No elimines la identidad ni confíes solo en la frase de recuperación. Comprueba que tienes el archivo guardado o el certificado de recuperación y su secreto.';

  @override
  String get settingsAnonymousRouting => 'Enrutado anónimo (onion)';

  @override
  String get settingsAnonymousEnabledHint =>
      'ahora se enruta por onion; se aplica en su próximo arranque';

  @override
  String get settingsAnonymousDisabledHint =>
      'ya no se enruta por onion; se aplica en su próximo arranque';

  @override
  String get settingsLazyMining => 'Cálculos en segundo plano (PoW)';

  @override
  String get settingsLazyMiningEnabledHint =>
      'El nodo busca una prueba de trabajo más fuerte. Esto carga el procesador y consume más batería.';

  @override
  String get settingsLazyMiningDisabledHint =>
      'Consumen más batería. No hacen falta para mensajes ni llamadas.';

  @override
  String get settingsManageIdentities => 'Gestionar las identidades';

  @override
  String get manageTitle => 'Gestionar las identidades';

  @override
  String get manageActive => 'activa';

  @override
  String get manageAnonOn => 'Enrutar de forma anónima';

  @override
  String get manageAnonOff => 'Dejar de enrutar de forma anónima';

  @override
  String get manageBind => 'Vincular una identidad existente';

  @override
  String get manageBindHint =>
      'Añade a esta maestra una identidad que ya tienes';

  @override
  String get manageBindBody =>
      'Introduce la contraseña propia de la identidad para añadirla a esta maestra. La identidad se comparte, no se copia: sigue siendo accesible también con su propia contraseña.';

  @override
  String get manageBindPassword => 'Contraseña de la identidad';

  @override
  String get manageBindLabel => 'Nombre dentro de esta maestra';

  @override
  String get manageBindError =>
      'No se pudo vincular: contraseña incorrecta, es una maestra, o ese nombre o identidad ya está aquí.';

  @override
  String get manageUnbind => 'Desvincular de esta maestra';

  @override
  String get manageUnbindBody =>
      'Quita esta identidad solo de esta maestra. Su espacio NO se elimina: sigue abriéndose con su propia contraseña y desde cualquier otra maestra que la incluya.';

  @override
  String get manageUnbindLastError =>
      'No se puede desvincular la última identidad. Elimínala o borra todos los datos.';

  @override
  String get manageDelete => 'Eliminar la identidad';

  @override
  String get manageDeleteBody =>
      'Borra esta identidad de forma permanente e irreversible: sus claves, contactos, mensajes y archivos se limpian del contenedor. Esto no se puede deshacer.';

  @override
  String get manageDeleteLastError =>
      'No se puede eliminar la última identidad. Usa «Borrar todos los datos» para quitarlo todo.';

  @override
  String get settingsDecoyMaster => 'Configurar el acceso señuelo';

  @override
  String get decoyTitle => 'Acceso señuelo (bajo coacción)';

  @override
  String get decoySubtitle =>
      'Una contraseña aparte que abre solo las identidades que selecciones abajo.';

  @override
  String get decoyWarning =>
      'Cualquiera a quien le des esta contraseña verá el contenido COMPLETO de cada identidad que marques. Incluye solo las que sean realmente seguras.';

  @override
  String get decoyPassword => 'Contraseña de coacción';

  @override
  String get decoyInclude => 'Identidades que se mostrarán bajo coacción';

  @override
  String get decoyCreate => 'Crear el acceso señuelo';

  @override
  String get decoyCreated => 'Acceso señuelo creado.';

  @override
  String get decoyPickOne => 'Selecciona al menos una identidad.';

  @override
  String get decoyClash =>
      'No se pudo crear la maestra de coacción. Inténtalo de nuevo o elige otra contraseña.';

  @override
  String get languageSystem => 'Como el sistema';

  @override
  String get chatRequestTitle => 'Este contacto quiere conectar contigo';

  @override
  String get actionAccept => 'Aceptar';

  @override
  String get actionBlock => 'Bloquear';

  @override
  String get actionOpen => 'Abrir';

  @override
  String get inviteAddContact => 'Añadir un contacto';

  @override
  String get inviteShowToContact => 'Enséñale esto a tu contacto';

  @override
  String get inviteTooLarge => 'la invitación es demasiado grande';

  @override
  String get inviteCopied => 'Invitación copiada';

  @override
  String get inviteIsSelf =>
      'Esa es tu propia invitación: no puedes añadirte a ti.';

  @override
  String get inviteCopyMine => 'Copiar mi invitación';

  @override
  String get identityDetails => 'Detalles de la identidad';

  @override
  String get identityPublicKey => 'clave pública';

  @override
  String get identityAlgo => 'algoritmo';

  @override
  String get invitePasteTheirs => 'Pega su invitación';

  @override
  String get inviteScanTooltip => 'Escanear un QR con la cámara';

  @override
  String get scanTitle => 'Escanear una invitación';

  @override
  String get scanHint =>
      'Apunta la cámara al código QR de invitación de tu contacto';

  @override
  String get scanUnavailable =>
      'Cámara no disponible: pega la invitación en su lugar';

  @override
  String get scanNotInvite => 'Ese QR no es una invitación de xVeil';

  @override
  String get scanTorchOn => 'Encender la linterna';

  @override
  String get scanTorchOff => 'Apagar la linterna';

  @override
  String get inviteAddButton => 'Añadir el contacto';

  @override
  String get inviteInvalid => 'Esa no es una invitación válida de xVeil';

  @override
  String get networkRouteTitle => 'Enrutar el tráfico (proxy o VPN)';

  @override
  String get networkRouteSubActive => 'Enrutado activo';

  @override
  String get networkRouteSubIdle => 'Enruta tu tráfico a través de veil';

  @override
  String get routeTitle => 'Enrutar el tráfico';

  @override
  String get routeSocks5Title => 'Enrutar mi tráfico (SOCKS5)';

  @override
  String get routeSocks5Hint =>
      'Abre un proxy SOCKS5 local y túnela su tráfico por veil hasta un nodo de salida. Apunta ahí un navegador o el proxy del sistema para eludir la censura y ocultar tu ubicación.';

  @override
  String get routeListenLabel => 'Dirección SOCKS5 local';

  @override
  String get routeListenHint =>
      'Solo loopback (por ejemplo, 127.0.0.1:1080): mantiene el proxy privado a este dispositivo.';

  @override
  String get routeListenInvalid =>
      'Usa un host:puerto de loopback, por ejemplo 127.0.0.1:1080';

  @override
  String get routeExitNodeLabel => 'Identificador del nodo de salida (64 hex)';

  @override
  String get routeExitNodeHint =>
      'node_id de una salida en la que confíes; por ejemplo, uno de tus propios nodos de «Mis nodos».';

  @override
  String get routeExitNodeInvalid =>
      'Debe ser un node_id hexadecimal de 64 caracteres';

  @override
  String get routeNeedExit =>
      'Indica el identificador de un nodo de salida por el que enrutar';

  @override
  String routeProxyAddress(String addr) {
    return 'Apunta tus aplicaciones o tu navegador a $addr';
  }

  @override
  String get routeServeTitle => 'Ser un nodo de salida';

  @override
  String get routeServeHint =>
      'Permite que otros pares saquen su tráfico a internet a través de este nodo. Cuantas más salidas, más resistente a la censura es la red, pero el tráfico parecerá originarse en este dispositivo.';

  @override
  String get routeAllowPrivate => 'Permitir redes privadas (avanzado)';

  @override
  String get routeAllowPrivateHint =>
      'Deja que la salida alcance direcciones loopback, RFC1918 o link-local. DESACTÍVALO en cualquier salida pública: impide llegar a servicios internos y a los puntos de metadatos de la nube.';

  @override
  String get routeAppliesNextStart =>
      'Los cambios se aplican la próxima vez que arranque el nodo.';

  @override
  String get vpnTitle => 'VPN del sistema';

  @override
  String get vpnHint =>
      'Enruta el tráfico del dispositivo por una salida de veil. La VPN arranca sola su transporte SOCKS5 local; el interruptor SOCKS5 aparte es solo para usar el proxy directamente.';

  @override
  String get vpnStatusRunning => 'Túnel de paquetes activo';

  @override
  String get vpnStatusStarting => 'Arrancando el túnel de paquetes…';

  @override
  String get vpnStatusStopping => 'Deteniendo el túnel de paquetes…';

  @override
  String get vpnStatusStopped => 'Túnel de paquetes detenido';

  @override
  String get vpnStatusError => 'Error del túnel de paquetes';

  @override
  String get vpnStatusUnsupported =>
      'El túnel de paquetes no está disponible en esta versión';

  @override
  String get vpnUnsupportedDetail =>
      'Esta versión de la plataforma todavía no tiene motor nativo de túnel de paquetes. SOCKS5 sigue disponible; xVeil no afirmará que hay una VPN activa.';

  @override
  String get vpnRouteMode => 'Selección del tráfico';

  @override
  String get vpnRouteAll => 'Todo el tráfico';

  @override
  String get vpnRouteInclude => 'Solo las subredes seleccionadas';

  @override
  String get vpnRouteExclude => 'Todo excepto las subredes seleccionadas';

  @override
  String get vpnApplicationRouting => 'Aplicaciones que usan la VPN';

  @override
  String get vpnApplicationAll => 'Todas las aplicaciones';

  @override
  String get vpnApplicationOnlySelected =>
      'Solo las aplicaciones seleccionadas';

  @override
  String get vpnApplicationOnlySelectedHint =>
      'Solo las aplicaciones de Android seleccionadas entran en el túnel; el resto usa la red normal.';

  @override
  String get vpnApplicationUnsupported =>
      'El enrutado por aplicación está disponible en Android. Las VPN de consumo de iOS y macOS no exponen la aplicación de origen; Linux y Windows necesitan un futuro backend de enrutado por proceso.';

  @override
  String get vpnApplicationSelect => 'Seleccionar aplicaciones';

  @override
  String get vpnApplicationNoneSelected => 'Selecciona al menos una aplicación';

  @override
  String vpnApplicationSelectedCount(Object count) {
    return '$count aplicaciones seleccionadas';
  }

  @override
  String get vpnApplicationPickerTitle => 'Aplicaciones que usan la VPN';

  @override
  String get vpnApplicationPickerEmpty =>
      'Android no ve ninguna aplicación que se pueda abrir.';

  @override
  String get vpnApplicationSearchEmpty =>
      'Ninguna aplicación coincide con esta búsqueda.';

  @override
  String vpnApplicationLoadError(Object error) {
    return 'No se pudieron listar las aplicaciones: $error';
  }

  @override
  String get oproxyCatalogTitle => 'Salidas oproxy';

  @override
  String get oproxyAddTitle => 'Añadir un oproxy';

  @override
  String get oproxyEditTitle => 'Editar el oproxy';

  @override
  String oproxyShareTitle(Object name) {
    return 'Compartir $name';
  }

  @override
  String get oproxyShareAdmissionHint =>
      'El enlace dice por qué nodo salir. Si le dejan pasar se decide en el servidor: añade su node id a la lista de la salida, o el enlace le dará un rechazo.';

  @override
  String get oproxyShareSend => 'Enviar a un contacto';

  @override
  String oproxyShareSent(Object name) {
    return 'Enviado a $name';
  }

  @override
  String get oproxyShareNoContacts => 'Aún no hay contactos a quien enviarlo';

  @override
  String get oproxyShareNotAccepted =>
      'Ese contacto aún no ha aceptado, así que no se envió nada';

  @override
  String get oproxyShareSendRefused =>
      'El enlace no se envió ni se guardó. Inténtalo de nuevo.';

  @override
  String get oproxyShareSendUnconfirmed =>
      'El enlace se guardó en el chat, pero no se confirmó el envío a la red. Comprueba el chat antes de reenviarlo.';

  @override
  String get oproxyName => 'Nombre';

  @override
  String get oproxyEmpty => 'Añade antes al menos una salida oproxy.';

  @override
  String get oproxyNoDefault =>
      'No hay ningún oproxy predeterminado configurado';

  @override
  String oproxyDefaultSummary(Object count) {
    return 'Cadena predeterminada: $count salidas';
  }

  @override
  String get oproxyDefaultOrderTitle => 'Oproxy predeterminado y alternativas';

  @override
  String get oproxyDefaultOrderAction =>
      'Configurar el predeterminado y las alternativas';

  @override
  String get oproxyPrimary => 'Oproxy principal';

  @override
  String get oproxyUseDefault => 'Usar la cadena predeterminada';

  @override
  String get oproxyVpnRouteTitle => 'Cadena oproxy principal de la VPN';

  @override
  String oproxyRouteSummary(Object fallbacks, Object primary) {
    return '$primary + $fallbacks alternativas';
  }

  @override
  String oproxyRouteSummaryNoFailover(Object primary) {
    return '$primary — alternativas desactivadas';
  }

  @override
  String get oproxyAutoFailover => 'Conmutación automática de oproxy';

  @override
  String get oproxyAutoFailoverHint =>
      'Las conexiones nuevas prueban la siguiente salida cuando la principal no consigue abrir ruta. Las conexiones existentes se quedan en su salida actual.';

  @override
  String get oproxyApplicationRoutesTitle => 'Rutas oproxy por aplicación';

  @override
  String get oproxyApplicationRoutesEmpty =>
      'No hay aplicaciones seleccionadas para esta VPN.';

  @override
  String oproxyApplicationRoutesCount(Object count) {
    return '$count excepciones por aplicación';
  }

  @override
  String get vpnIncludedCidrs => 'Subredes incluidas';

  @override
  String get vpnExcludedCidrs => 'Subredes excluidas';

  @override
  String get vpnCidrsHint =>
      'Un CIDR IPv4 o IPv6 por línea, por ejemplo 10.20.0.0/16';

  @override
  String get vpnCidrsInvalid => 'Cada ruta debe ser un CIDR IPv4 o IPv6 válido';

  @override
  String get vpnIncludedCountries => 'Países enrutados por la VPN (GeoIP)';

  @override
  String get vpnExcludedCountries => 'Países que evitan la VPN (GeoIP)';

  @override
  String get vpnCountriesHint =>
      'Códigos de país de dos letras separados por espacios o comas, por ejemplo KZ, RU. Usa la instantánea de IPdeny incluida; el GeoIP es aproximado.';

  @override
  String get vpnCountriesInvalid =>
      'Usa códigos de país de dos letras, como KZ';

  @override
  String get vpnRouteDns => 'Enrutar el DNS por la VPN';

  @override
  String get vpnRouteDnsHint =>
      'Instala los servidores DNS elegidos en la interfaz del túnel para evitar fugas del resolvedor.';

  @override
  String get vpnDnsServers => 'Servidores DNS';

  @override
  String get vpnDnsHint => 'Una dirección IPv4 o IPv6 por línea';

  @override
  String get vpnDnsInvalid => 'Cada servidor DNS debe ser una dirección IP';

  @override
  String get vpnAllowLan => 'Permitir la red local';

  @override
  String get vpnAllowLanHint =>
      'Mantiene accesibles las subredes privadas y link-local fuera del túnel.';

  @override
  String get vpnMtu => 'MTU del túnel';

  @override
  String get vpnMtuHint =>
      'Entre 1280 y 9000; 1280 es seguro tanto en rutas IPv4 como IPv6';

  @override
  String get vpnMtuInvalid => 'La MTU debe estar entre 1280 y 9000';

  @override
  String get vpnNeedsListen =>
      'La dirección SOCKS5 local debe ser un host:puerto de loopback, por ejemplo 127.0.0.1:1080. La VPN escucha ahí ella misma.';

  @override
  String get vpnStartAlreadyRunning =>
      'Un túnel de la sesión anterior aún se está cerrando. Inténtalo de nuevo en un momento.';

  @override
  String get vpnStartInvalidArgument =>
      'El motor de paquetes rechazó uno de los ajustes: revisa la dirección SOCKS5 local, los servidores DNS y la MTU.';

  @override
  String get vpnStartClosed =>
      'El motor de paquetes está detenido. Reinicia la aplicación e inténtalo de nuevo.';

  @override
  String get vpnStartRefused => 'El motor de paquetes se negó a iniciarse.';

  @override
  String get vpnStartWorkersStranded =>
      'Demasiados hilos del motor de sesiones anteriores están bloqueados; iniciar otro empeoraría la situación. Reinicia la aplicación.';

  @override
  String get vpnStartStoppedDuringStartup =>
      'El túnel se inició y se detuvo antes de transportar nada.';

  @override
  String get vpnStartSelectorMissing =>
      'Android no proporcionó lo que necesita el enrutamiento por aplicación. Enruta todo el tráfico o inténtalo de nuevo.';

  @override
  String get vpnStartEngineMissing =>
      'Esta compilación no tiene motor de paquetes, así que la VPN del sistema no puede funcionar.';

  @override
  String get vpnNeedsProxy =>
      'Elige antes un nodo de salida válido. La VPN arranca sola su transporte SOCKS5.';

  @override
  String get vpnStart => 'Iniciar la VPN';

  @override
  String get vpnStop => 'Detener la VPN';

  @override
  String get networkNodesTitle => 'Mis nodos';

  @override
  String get networkNodesSub => 'Añade un nodo por SSH, ejecuta ogate u oproxy';

  @override
  String networkNodesSubCount(int count) {
    return '$count nodos';
  }

  @override
  String get nodesTitle => 'Mis nodos';

  @override
  String get nodesEmpty => 'Todavía no hay nodos';

  @override
  String get nodesEmptyHint =>
      'Añade un servidor tuyo como salida o relé y luego enruta tu tráfico por él desde «Enrutar el tráfico».';

  @override
  String get nodesAdd => 'Añadir un nodo';

  @override
  String get nodesAddChoiceTitle => '¿Qué tipo de nodo vas a añadir?';

  @override
  String get nodesAddExisting => 'Añadir un nodo existente';

  @override
  String get nodesAddExistingHint =>
      'Registra un nodo que ya está instalado y tiene identificador.';

  @override
  String get nodesAddExistingFieldsHint =>
      'Obligatorios: la etiqueta y el identificador del nodo. Los campos de SSH son opcionales y solo hacen falta para gestionar el servidor. Abajo puedes guardar una contraseña o una clave en el almacenamiento cifrado de xVeil.';

  @override
  String get nodesBootstrapNew => 'Instalar un nodo nuevo por SSH';

  @override
  String get nodesBootstrapNewHint =>
      'Instala veil en un servidor Linux; su identificador de nodo se guardará automáticamente.';

  @override
  String get nodesBootstrapFieldsHint =>
      'Obligatorios: la etiqueta, el host SSH y el usuario SSH. El puerto es 22 de forma predeterminada. Abajo puedes guardar una contraseña o una clave; el identificador del nodo se guarda tras la instalación.';

  @override
  String get nodesBootstrapContinue => 'Continuar con la instalación';

  @override
  String get nodeEdit => 'Editar el nodo';

  @override
  String get nodeLabelLabel => 'Etiqueta *';

  @override
  String get nodeLabelRequired => 'Escribe una etiqueta';

  @override
  String get nodeIdLabel => 'Identificador del nodo (64 hex, opcional)';

  @override
  String get nodeIdRequiredLabel => 'Identificador del nodo (64 hex) *';

  @override
  String get nodeIdHintText =>
      'El identificador veil del nodo: permite enrutar tu tráfico a través de él.';

  @override
  String get nodeIdInvalid =>
      'Debe ser un identificador hexadecimal de 64 caracteres';

  @override
  String get nodeIdRequired =>
      'Escribe el identificador de 64 caracteres del nodo existente';

  @override
  String get nodeSshHostLabel => 'Host SSH (opcional)';

  @override
  String get nodeSshHostRequiredLabel => 'Host SSH *';

  @override
  String get nodeSshHostRequired => 'Escribe el host SSH del servidor nuevo';

  @override
  String get nodeSshPortLabel => 'Puerto SSH (22 de forma predeterminada)';

  @override
  String get nodeSshUserLabel => 'Usuario SSH (opcional)';

  @override
  String get nodeSshUserRequiredLabel => 'Usuario SSH *';

  @override
  String get nodeSshUserRequired => 'Escribe el usuario SSH del servidor nuevo';

  @override
  String get actionSave => 'Guardar';

  @override
  String get nodeRemove => 'Quitar el nodo';

  @override
  String get nodeRemoveConfirm =>
      '¿Quitar este nodo de tu lista? El servidor remoto no se toca.';

  @override
  String get nodeUseAsExit => 'Usar como salida de enrutado';

  @override
  String get nodeUseAsExitDone => 'Definido como tu salida de enrutado SOCKS5';

  @override
  String get nodeNeedsNodeId =>
      'Añade el identificador del nodo para enrutar a través de él';

  @override
  String get nodeProvision => 'Instalar el nodo veil por SSH';

  @override
  String get nodeManage => 'Gestionar el nodo';

  @override
  String get nodeInventory => 'Inspeccionar la instalación y el estado';

  @override
  String get nodeShareEntry => 'Compartir una entrada a la red';

  @override
  String get nodeShareEntryHint =>
      'Pregunta al nodo cómo se le puede alcanzar y entrega eso. El enlace añade este nodo como PUNTO DE ENTRADA: sin contacto, sin chat y sin nada sobre quién lo compartió.';

  @override
  String nodeShareEntryTitle(Object name) {
    return 'Punto de entrada: $name';
  }

  @override
  String get nodeShareEntryNone =>
      'El nodo no dio una dirección a la que se pueda llamar';

  @override
  String get fleetUpdateTitle => 'Actualización de nodos';

  @override
  String get fleetUpdateCheck => 'Consultar los nodos';

  @override
  String fleetUpdateApply(Object count) {
    return 'Actualizar $count nodo(s)';
  }

  @override
  String get fleetUpdateCurrent => 'Al día';

  @override
  String get fleetUpdateUnreachable => 'No respondió';

  @override
  String get fleetUpdateNothing => 'Nada que actualizar';

  @override
  String get fleetUpdateNotChecked =>
      'Pregunta a los nodos qué ejecutan y luego decide';

  @override
  String get fleetUpdateUnreachableNote =>
      'No se pudo llegar a estos, así que no entran en la actualización:';

  @override
  String get nodeAutoUpdate => 'Mantener este nodo actualizado';

  @override
  String get nodeAutoUpdateHint =>
      'El servidor busca a diario una nueva versión de veil y la instala como root, sin supervisión. Recomendamos actualizar de forma consciente: esto confía en quien pueda publicar una versión, porque el resumen que verifica se publica junto al binario. Guarda el binario anterior y lo restaura si el nodo no vuelve.';

  @override
  String get nodeExitRefusesThisDevice =>
      'Esta salida aún no admite a nadie: añade el node id de este dispositivo a proxy.exit.allowed_node_ids en el servidor, o rechazará todo flujo tras actualizar el nodo.';

  @override
  String get nodeInstallUpdate => 'Instalar o actualizar el software';

  @override
  String get nodeServices => 'Servicios';

  @override
  String get nodeAdvancedConfig => 'Configuración avanzada';

  @override
  String get nodeServiceStatus => 'Estado';

  @override
  String get nodeServiceStart => 'Iniciar';

  @override
  String get nodeServiceStop => 'Detener';

  @override
  String get nodeServiceRestart => 'Reiniciar';

  @override
  String get nodeServiceEnable => 'Activar e iniciar';

  @override
  String get nodeServiceDisable => 'Detener y desactivar';

  @override
  String get nodeConfigLoad => 'Cargar desde el servidor';

  @override
  String get nodeConfigApply => 'Validar, aplicar y reiniciar';

  @override
  String get exitAdmissionTitle => 'Quién puede salir por este nodo';

  @override
  String get exitAdmissionNobody =>
      'Nadie. La salida está activa y la lista vacía, así que rechaza todo flujo.';

  @override
  String get exitAdmissionOpen => 'Salida abierta: cualquier nodo puede usarla';

  @override
  String get exitAdmissionAddHint => 'node id (64 hex)';

  @override
  String get exitAdmissionAdd => 'Admitir';

  @override
  String get exitAdmissionInvalid =>
      'Un node id son 64 caracteres hexadecimales';

  @override
  String get exitAdmissionUnsaved =>
      'Editado aquí. Pulsa Aplicar para enviarlo al servidor.';

  @override
  String get exitAdmissionUnreadable =>
      'No se pudo leer la configuración: la lista de salida ocupa varias líneas o la tabla aparece dos veces. Edítala en el texto de abajo.';

  @override
  String get nodeConfigNotLoaded =>
      'Carga la configuración actual del servidor antes de editarla.';

  @override
  String get nodeUninstallSoftware =>
      'Desinstalar el software (conservar los datos)';

  @override
  String get nodeDebootstrap =>
      'Desinstalar por completo el nodo (borrarlo todo)';

  @override
  String get nodeDebootstrapConfirm =>
      'Esto elimina de forma permanente la identidad del nodo remoto, su estado, sus configuraciones y todo el software de veil, ogate y oproxy. Escribe DELETE para continuar.';

  @override
  String get nodeDebootstrapType => 'Escribe DELETE';

  @override
  String get nodeOperationOutput => 'Salida del servidor';

  @override
  String get nodeOperationRun => 'Ejecutar el comando';

  @override
  String get nodeSelectServices => 'Seleccionar servicios';

  @override
  String get provisionTitle => 'Instalar por SSH';

  @override
  String get provisionReleaseSection => 'Versión de veil-cli';

  @override
  String get provisionReleaseTarget => 'Arquitectura del servidor';

  @override
  String get provisionReleaseTargetX64 => 'Linux x86_64 (musl portátil)';

  @override
  String get provisionReleaseTargetArm64 => 'Linux ARM64 (musl portátil)';

  @override
  String get provisionReleaseRefresh => 'Actualizar los campos de GitHub';

  @override
  String get provisionSourceGithub => 'Versión de GitHub';

  @override
  String get provisionSourceCustom => 'Enlace personalizado';

  @override
  String get provisionReleaseLoading =>
      'Cargando la última versión desde GitHub…';

  @override
  String provisionReleaseLoaded(String tag) {
    return 'Versión de GitHub $tag cargada';
  }

  @override
  String provisionReleaseError(String error) {
    return 'No se pudo rellenar automáticamente desde GitHub: $error. Puedes escribir ambos valores a mano.';
  }

  @override
  String get provisionReleaseUrl => 'URL de la versión de veil-cli';

  @override
  String get provisionReleaseHint =>
      'Se rellena automáticamente desde la versión oficial de GitHub de veilnetwork/veil. Elige «Enlace personalizado» para cambiarla.';

  @override
  String get provisionCustomReleaseHint =>
      'Escribe un enlace HTTPS directo a tu binario. También tienes que indicar su SHA-256 abajo.';

  @override
  String get provisionSha256 => 'SHA-256 de veil-cli';

  @override
  String get provisionSha256Hint =>
      'Obligatorio. El SHA-256 de 64 caracteres hexadecimales publicado junto a ese binario. Si la descarga no coincide, la instalación se aborta en el servidor: esto es lo que impide que un binario manipulado se ejecute como root.';

  @override
  String get provisionRunExit =>
      'Funcionar como salida (enrutar mi tráfico por él)';

  @override
  String get provisionComponents => 'Componentes';

  @override
  String get provisionTransports => 'Transportes entrantes';

  @override
  String get provisionTransportObfs4TcpHint =>
      'Escucha TCP ofuscada para conexiones entre pares resistentes a la censura.';

  @override
  String get provisionTransportTcpHint =>
      'Escucha TCP simple, sin cifrado de transporte.';

  @override
  String get provisionTransportTlsHint =>
      'Escucha TCP protegida por el certificado TLS compartido de abajo.';

  @override
  String get provisionTransportQuicHint =>
      'Escucha QUIC sobre UDP, protegida por el certificado TLS compartido de abajo.';

  @override
  String get provisionTransportWsHint =>
      'WebSocket sin cifrar. Sin certificado, así que sobrevive a un proxy HTTP pero no a un observador: ponlo detrás de un frontal TLS o usa mejor wss.';

  @override
  String get provisionTransportWssHint =>
      'Escucha WebSocket segura, protegida por el certificado TLS compartido de abajo.';

  @override
  String provisionTransportPort(String transport) {
    return 'Puerto de $transport';
  }

  @override
  String provisionTransportNetwork(String protocol) {
    return 'Protocolo de red: $protocol';
  }

  @override
  String get provisionTransportCommon => 'Ajustes de transporte compartidos';

  @override
  String get provisionTransportCommonHint =>
      'Estos valores se aplican a todos los transportes entrantes seleccionados.';

  @override
  String get provisionAdvertiseHost => 'Host o IP pública (opcional)';

  @override
  String get provisionAdvertiseHostHint =>
      'Se anuncia la misma dirección pública para todos los transportes seleccionados; cada uno conserva su propio puerto.';

  @override
  String get provisionTlsShared => 'Certificado TLS';

  @override
  String provisionTlsSharedHint(String transports) {
    return 'Lo usan: $transports. Elige cómo se le entrega el certificado a cada transporte TLS seleccionado.';
  }

  @override
  String get provisionTlsMode => 'Origen del certificado';

  @override
  String get provisionTlsModeExisting => 'Archivos existentes';

  @override
  String get provisionTlsModeAutomatic => 'Automático';

  @override
  String get provisionTlsModeSelfSigned => 'Autofirmado';

  @override
  String get provisionTlsAutomaticName => 'Dominio o IP (sustitución opcional)';

  @override
  String get provisionTlsAutomaticNameHint =>
      'Déjalo vacío para usar el host o la IP pública de arriba. Un nombre DNS obtiene Let\'s Encrypt; una IP obtiene un certificado autofirmado con un SAN de IP.';

  @override
  String get provisionTlsLetsEncryptHint =>
      'Let\'s Encrypt se solicitará en el servidor. El dominio debe apuntar a este servidor y el puerto TCP 80 de entrada debe estar abierto. La renovación se configura automáticamente.';

  @override
  String get provisionTlsIpHint =>
      'Una dirección IP no puede usar aquí el flujo estándar de Let\'s Encrypt. En el servidor se generará un certificado autofirmado con esta IP en su SAN.';

  @override
  String get provisionTlsUnknownHint =>
      'Escribe aquí un dominio o una IP, o indica arriba el host o la IP pública.';

  @override
  String get provisionTlsEmail => 'Correo de la cuenta de Let\'s Encrypt';

  @override
  String get provisionTlsAgreeTerms =>
      'Acepto las condiciones del servicio de Let\'s Encrypt';

  @override
  String get provisionTlsSelfSignedName => 'Dominio o IP del certificado';

  @override
  String get provisionTlsSelfSignedNameHint =>
      'El valor se escribe en el nombre alternativo del sujeto (DNS o IP) del certificado.';

  @override
  String get provisionTlsSelfSignedDays => 'Validez en días (1–3650)';

  @override
  String get provisionTlsSelfSignedHint =>
      'Los clientes tienen que confiar en este certificado autofirmado de forma explícita. Su clave privada se genera y se queda en el servidor.';

  @override
  String get provisionTlsCert => 'Ruta remota del certificado TLS';

  @override
  String get provisionTlsKey => 'Ruta remota de la clave privada TLS';

  @override
  String get provisionTlsCa => 'Ruta remota de la CA de TLS (opcional)';

  @override
  String provisionComponentUrl(String component) {
    return 'URL de la versión de $component';
  }

  @override
  String provisionComponentSha(String component) {
    return 'SHA-256 de $component';
  }

  @override
  String get provisionScriptLabel =>
      'Se ejecuta en el servidor como root: revísalo antes de lanzarlo.';

  @override
  String get provisionPskMissing =>
      'Esta versión no incluye la PSK de despliegue, así que el nodo no puede unirse a la red. La instalación no está disponible.';

  @override
  String get provisionRun => 'Ejecutar por SSH';

  @override
  String get provisionRunning =>
      'Instalando… (minar la identidad puede tardar un rato)';

  @override
  String get provisionNeedUrl => 'Escribe una URL https de la versión';

  @override
  String get provisionInvalidConfig =>
      'Revisa los campos obligatorios de versión, transporte, puerto y TLS';

  @override
  String get provisionAddedPeer => 'Servidor añadido a la lista de pares';

  @override
  String provisionPeerFailed(String reason) {
    return 'No se pudo añadir el servidor como par: $reason';
  }

  @override
  String get provisionAddedProxy =>
      'Salida oproxy añadida a la lista de proxies';

  @override
  String get provisionProxyNeedsNodeId =>
      'oproxy se instaló, pero el servidor no devolvió ningún identificador de nodo: no se puede añadir a la lista de proxies';

  @override
  String get provisionSavedNodeId =>
      'Se guardó el identificador de nodo que devolvió el servidor';

  @override
  String get nodeSshConnect => 'Conectar por SSH';

  @override
  String sshDialogTitle(String host) {
    return 'SSH a $host';
  }

  @override
  String get sshUsePassword => 'Contraseña';

  @override
  String get sshUseKey => 'Clave privada';

  @override
  String get sshPasswordLabel => 'Contraseña';

  @override
  String get sshRemoteConfigEmpty =>
      'El servidor no devolvió una configuración legible.';

  @override
  String get sshKeyLabel => 'Clave privada (PEM)';

  @override
  String get sshKeyPassphraseLabel => 'Frase de la clave (opcional)';

  @override
  String get sshCredsNotSaved =>
      'Las credenciales que escribas aquí se usan una sola vez. Gestiona las credenciales guardadas en la ficha del nodo.';

  @override
  String get sshCredentialsTitle => 'Autenticación SSH';

  @override
  String get sshSavedPasswordLabel => 'Contraseña SSH guardada (opcional)';

  @override
  String get sshSavedPasswordHint =>
      'Déjalo vacío para quitar la contraseña guardada.';

  @override
  String get sshCredentialsEncryptedHint =>
      'La contraseña y la clave privada se guardan únicamente dentro del contenedor cifrado de xVeil.';

  @override
  String get sshCredentialsEndpointCleared =>
      'El extremo SSH cambió, así que la contraseña y la clave guardadas se borraron por seguridad.';

  @override
  String get sshGenerateEd25519 => 'Generar una clave Ed25519';

  @override
  String get sshRegenerateEd25519 => 'Generar una clave Ed25519 nueva';

  @override
  String get sshSavedEd25519Title => 'Clave Ed25519 guardada';

  @override
  String get sshPublicKeyLabel =>
      'Añade esta línea al archivo ~/.ssh/authorized_keys del servidor:';

  @override
  String get sshCopyPublicKey => 'Copiar la clave pública';

  @override
  String get sshPublicKeyCopied => 'Clave pública copiada';

  @override
  String get sshRemoveSavedKey => 'Quitar la clave guardada';

  @override
  String get sshUseSavedKeyHint =>
      'Déjalo vacío para usar la clave Ed25519 guardada.';

  @override
  String get sshOtherKeyLabel => 'Otra clave privada (PEM, solo esta vez)';

  @override
  String get sshCredentialRequired =>
      'Escribe una contraseña o una clave privada';

  @override
  String get sshCredentialsSaving => 'Guardando…';

  @override
  String sshCredentialsSaveFailed(String error) {
    return 'No se pudieron guardar las credenciales SSH: $error';
  }

  @override
  String nodeRegistrySaveFailed(String error) {
    return 'No se pudo guardar la lista de nodos: $error';
  }

  @override
  String nodeHostKeyNotRemembered(String error) {
    return 'No se pudo guardar la clave del host: $error. La próxima conexión volverá a pedir que la confirmes.';
  }

  @override
  String nodeRemoteChangedLocalNot(String error) {
    return 'El servidor cambió, pero la app no pudo registrarlo: $error';
  }

  @override
  String sshKeyGenerationFailed(String error) {
    return 'No se pudo generar la clave: $error';
  }

  @override
  String get sshConnectRun => 'Conectar y comprobar';

  @override
  String get sshConnecting => 'Conectando…';

  @override
  String sshDone(String code) {
    return 'Hecho (salida $code)';
  }

  @override
  String sshError(String err) {
    return 'Falló: $err';
  }

  @override
  String get nodeCheckReachable => 'Comprobar la accesibilidad';

  @override
  String get nodeChecking => 'Comprobando…';

  @override
  String get nodeReachable => 'Accesible';

  @override
  String get nodeUnreachable => 'No accesible';

  @override
  String get networkExtTitle => 'Extensiones (Lua)';

  @override
  String get networkExtSub => 'Cargar complementos en un entorno aislado';

  @override
  String get networkComingLater => 'Llegará en una fase posterior';

  @override
  String get networkFileLimit =>
      'No se pudo iniciar el nodo. xVeil alcanzó el límite de archivos y conexiones abiertos. Cierra la aplicación por completo y vuelve a abrirla.';

  @override
  String get networkStatusError => 'Error';

  @override
  String get networkBackgroundTitle => 'Seguir funcionando en segundo plano';

  @override
  String get networkBackgroundHint =>
      'Solo en Android. Mantiene activos el nodo, el proxy y la entrega de mensajes con la ventana cerrada. La sesión sigue en memoria y xVeil comprueba el acceso al volver a abrir la aplicación. Android muestra una notificación permanente y puede aumentar el consumo de batería.';

  @override
  String get networkBackgroundAllowTitle =>
      'Permitir el trabajo en segundo plano';

  @override
  String get networkBackgroundAllowBody =>
      'Para que lleguen los mensajes con xVeil en segundo plano, permítele funcionar sin restricciones de batería. En algunos teléfonos (por ejemplo, Xiaomi o Samsung) TAMBIÉN tienes que activar el «Inicio automático» o quitar los límites de batería en los ajustes de la aplicación.';

  @override
  String get networkBackgroundAllowGrant => 'Permitir';

  @override
  String get networkBackgroundOpenSettings => 'Ajustes de la aplicación';

  @override
  String get callBatteryAllowTitle =>
      '¿Mantener las llamadas en segundo plano?';

  @override
  String get callBatteryAllowBody =>
      'Algunos teléfonos cortan la llamada cuando sales de xVeil. Permítele ignorar la optimización de batería para que las llamadas sigan en segundo plano.';

  @override
  String get networkBackgroundLater => 'Más tarde';

  @override
  String get peersTitle => 'Pares conectados';

  @override
  String get peersSectionActive => 'Activos';

  @override
  String get peersSectionInactive => 'Inactivos';

  @override
  String get peersEmpty => 'Todavía no hay pares';

  @override
  String get peersEmptyHint =>
      'Cuando tu nodo se conecte con otros, aparecerán aquí.';

  @override
  String get peerActiveNow => 'activo ahora';

  @override
  String get peerNeverSeen => 'todavía sin conectar';

  @override
  String get peerLastSeenLabel => 'última actividad';

  @override
  String get peerDetailsTitle => 'Detalles del par';

  @override
  String get peerFieldNodeId => 'node_id';

  @override
  String get peerFieldTransport => 'transporte';

  @override
  String get peerFieldState => 'estado';

  @override
  String get peerFieldDirection => 'dirección';

  @override
  String get peerFieldLastSeen => 'última actividad (según este dispositivo)';

  @override
  String get peerStateActive => 'Activo';

  @override
  String get peerStateConnecting => 'Conectando';

  @override
  String get peerStateClosed => 'Desconectado';

  @override
  String get peerStateUnknown => 'Desconocido';

  @override
  String get peerDirInbound => 'Entrante';

  @override
  String get peerDirOutbound => 'Saliente';

  @override
  String get peerDirUnknown => 'Desconocida';

  @override
  String get timeJustNow => 'ahora mismo';

  @override
  String timeMinutesAgo(int n) {
    return 'hace $n min';
  }

  @override
  String timeHoursAgo(int n) {
    return 'hace $n h';
  }

  @override
  String timeDaysAgo(int n) {
    return 'hace $n d';
  }

  @override
  String get peersAddAction => 'Añadir un par';

  @override
  String get peersAddTitle => 'Añadir un par mediante un enlace';

  @override
  String get peersAddHint =>
      'Pega un enlace veil:bootstrap. Un nodo genera el suyo con `veil-cli bootstrap invite`; un servidor ya desplegado lo guarda aquí automáticamente.';

  @override
  String get peersAddFieldLabel => 'Enlace de arranque';

  @override
  String get peersAddPaste => 'Pegar';

  @override
  String peersAddInvalid(String reason) {
    return 'No es un enlace de arranque: $reason';
  }

  @override
  String get peersAddNoTransport =>
      'Este enlace lleva una identidad, pero ninguna dirección, así que no hay adónde llamar. Úsalo para añadir un contacto en su lugar.';

  @override
  String get peersAddNoNode => 'El nodo todavía no está en marcha';

  @override
  String get peersAddDone => 'Par añadido';

  @override
  String peersAddFailed(String reason) {
    return 'No se pudo añadir el par: $reason';
  }

  @override
  String peersAddResolved(String nodeId, String transport) {
    return 'nodo $nodeId… vía $transport';
  }

  @override
  String get peersShareAction => 'Compartir nodos de entrada';

  @override
  String get peersShareTitle => 'Compartir nodos de entrada';

  @override
  String get peersShareSubtitle =>
      'Elige nodos para darle a alguien puntos de entrada que funcionen: útil si donde está bloquean las semillas predeterminadas. Esto comparte SOLO esos nodos, nunca tu identidad.';

  @override
  String get peersShareNone =>
      'No hay nodos de entrada conocidos que compartir';

  @override
  String get peersShareSelectOne => 'Selecciona al menos un nodo';

  @override
  String get peersShareGenerate => 'Generar el enlace';

  @override
  String get peersShareScanHint =>
      'Pídele que lo escanee o que abra el enlace en xVeil';

  @override
  String get peerActiveBadge => 'activo';

  @override
  String peersImported(int n) {
    return 'Se añadieron $n nodos de entrada';
  }

  @override
  String get onboardRepeatPassword => 'Repite la contraseña';

  @override
  String get onboardPasswordTitle => 'Elige una contraseña';

  @override
  String get onboardPasswordSubtitle =>
      'Esta contraseña abre tu espacio en este dispositivo. No hay forma de restablecerla.';

  @override
  String get onboardPasswordTooShort => 'Usa al menos 6 caracteres';

  @override
  String get onboardPasswordMismatch => 'Las contraseñas no coinciden';

  @override
  String get securityCenterTooltip => 'Seguridad';

  @override
  String get securityCenterAnonymousOn => 'Esta identidad se enruta por onion';

  @override
  String get securityCenterAnonymousOff =>
      'Esta identidad no se enruta por onion';

  @override
  String get securityCenterTitle => 'Seguridad y red';

  @override
  String get callStartTooltip => 'Llamar';

  @override
  String get callAudio => 'Llamada de voz';

  @override
  String get callVideo => 'Videollamada';

  @override
  String get callScreen => 'Compartir la pantalla';

  @override
  String get callIncoming => 'Llamada entrante';

  @override
  String get callDialing => 'Llamando…';

  @override
  String get callConnecting => 'Conectando…';

  @override
  String get callActive => 'En llamada';

  @override
  String get callAccept => 'Aceptar';

  @override
  String get callDecline => 'Rechazar';

  @override
  String get callEnd => 'Colgar';

  @override
  String get callCancel => 'Cancelar';

  @override
  String get callEnded => 'Llamada finalizada';

  @override
  String get callMicOn => 'Micrófono activado';

  @override
  String get callMicOff => 'Micrófono silenciado';

  @override
  String get callPeerMicOff => 'Silenció su micrófono';

  @override
  String get callCameraOn => 'Cámara activada';

  @override
  String get callCameraOff => 'Cámara apagada';

  @override
  String get callDevices => 'Dispositivos';

  @override
  String get callSettingsAudio => 'Audio';

  @override
  String get callSettingsVideo => 'Vídeo';

  @override
  String get callAudioOutput => 'Salida de audio';

  @override
  String get callSpeaker => 'Altavoz';

  @override
  String get callEarpiece => 'Auricular del teléfono';

  @override
  String get callCameras => 'Cámaras';

  @override
  String get callSpeakers => 'Dispositivos de salida';

  @override
  String get callSystemAudioInput => 'Micrófono del sistema';

  @override
  String get callSystemAudioOutput => 'Salida del sistema';

  @override
  String get callMicrophones => 'Micrófonos';

  @override
  String get callDisplays => 'Monitores';

  @override
  String get callWindows => 'Ventanas';

  @override
  String get callNoAudioDevices => 'No hay dispositivos de audio disponibles';

  @override
  String get callNoCaptureDevices =>
      'No hay dispositivos de captura disponibles';

  @override
  String get callDeviceSwitchFailed => 'No se pudo cambiar de dispositivo';

  @override
  String get callConnectionFailed => 'No se pudo establecer la llamada.';

  @override
  String get callSwitchCamera => 'Cambiar de cámara';

  @override
  String get callScreenOn => 'Compartiendo la pantalla';

  @override
  String get callScreenOff => 'Compartir la pantalla';

  @override
  String get callScreenWaiting => 'Esperando la pantalla compartida…';

  @override
  String get callScreenPermissionRequired =>
      'Permite la grabación de pantalla para xveil en los Ajustes del sistema y vuelve a intentarlo';

  @override
  String get callOpenScreenSettings => 'Abrir los Ajustes';

  @override
  String get groupCallOngoing => 'Llamada de grupo en curso';

  @override
  String get groupCallJoinAction => 'Unirse';

  @override
  String get callVideoPaused => 'Vídeo en pausa';

  @override
  String get callVideoWaiting => 'Esperando el vídeo…';

  @override
  String get callPathOnion => 'Anónima (onion)';

  @override
  String get callPathRelay => 'Por relé';

  @override
  String get callPathP2P => 'Directa (P2P)';

  @override
  String get callPathNoDirectSession => 'sin enlace directo';

  @override
  String get groupCallTitle => 'Llamada de grupo';

  @override
  String get groupCallIncoming => 'Llamada de grupo entrante';

  @override
  String get groupCallPlatformUnavailable =>
      'Las llamadas de grupo y los canales de voz no están disponibles en esta plataforma.';

  @override
  String get groupCallStartAudio => 'Iniciar una llamada de grupo de voz';

  @override
  String get groupCallConnectionFailed =>
      'No se pudo conectar a la llamada de grupo.';

  @override
  String get groupCallStartVideo => 'Iniciar una videollamada de grupo';

  @override
  String get callRequireP2P =>
      'Permite P2P para este contacto en los ajustes del chat.';

  @override
  String get callLocalBusy => 'Ya hay otra llamada activa';

  @override
  String get callMediaStopping =>
      'xVeil todavía está liberando el micrófono y la cámara de la llamada anterior. Vuelve a intentarlo en unos segundos.';

  @override
  String get groupCallLeave => 'Salir de la llamada';

  @override
  String get groupCallEndEveryone => 'Finalizar para todos';

  @override
  String get groupCallMinimize => 'Minimizar la llamada de grupo';

  @override
  String get groupCallExpand => 'Abrir la llamada de grupo';

  @override
  String get settingsNickname => 'Apodo';

  @override
  String get settingsNicknameHint =>
      'Reserva un @nombre por el que puedan encontrarte';

  @override
  String get videoPlayError => 'No se pudo reproducir este vídeo';

  @override
  String get videoPlayUnsupported =>
      'El decodificador integrado no admite este formato. En Linux, los códecs GStreamer del sistema pueden añadir otros formatos.';

  @override
  String get emojiSearchHint => 'Buscar emoji';

  @override
  String get chatEmojiTooltip => 'Emoji';

  @override
  String get chatMoreActions => 'Más acciones';

  @override
  String get composerCamera => 'Cámara';

  @override
  String get composerUploadPhoto => 'Subir una foto';

  @override
  String get composerUploadVideo => 'Subir un vídeo';

  @override
  String get composerUploadFile => 'Subir un archivo';

  @override
  String get composerPoll => 'Encuesta';

  @override
  String get composerLocation => 'Ubicación';

  @override
  String get composerPlanned => 'Previsto';

  @override
  String get composerGif => 'GIF';

  @override
  String get composerGifLocal => 'Elegir un GIF del dispositivo';

  @override
  String get composerGifPrivacy =>
      'Sin búsqueda externa de GIF: tu consulta nunca sale de xVeil.';

  @override
  String get composerCameraUnavailable =>
      'La captura con la cámara no está disponible en este dispositivo';

  @override
  String get nicknameTitle => 'Apodo';

  @override
  String get nicknameIntro =>
      'Un apodo es un @nombre público en la red veil que apunta a esta identidad. Reservarlo cuesta prueba de trabajo: los nombres cortos cuestan mucho más. Un nombre puede arrebatarse con estrictamente más trabajo, así que puedes reforzar el tuyo cuando quieras.';

  @override
  String get nicknameFieldLabel => 'Nombre (a–z, 0–9, _)';

  @override
  String get nicknameCheck => 'Comprobar la disponibilidad';

  @override
  String get nicknameFree => 'Disponible';

  @override
  String get nicknameMineVerdict => 'Ya es tuyo';

  @override
  String nicknameTakenWeight(String weight) {
    return 'Ocupado: peso de protección $weight';
  }

  @override
  String get nicknameClaim => 'Reservar el nombre';

  @override
  String get nicknameNoIdentityKeyHere =>
      'Este dispositivo no tiene copia de la clave de la identidad, así que no puede reclamar un nombre para ella. Recláma­lo desde el dispositivo que guarda la identidad, o trae aquí primero su certificado de recuperación.';

  @override
  String get nicknameMiningLabel => 'Minando la prueba de trabajo…';

  @override
  String nicknameMiningStats(String weight, String target, String hashes) {
    return 'peso $weight / $target · $hashes hashes';
  }

  @override
  String get nicknamePublishing => 'Publicando…';

  @override
  String get nicknameWeightExplain =>
      'El peso de protección es la prueba de trabajo acumulada que sostiene el nombre; el valor mostrado es el peso actual en la red. Arrebatarlo exige estrictamente más trabajo, y reforzarlo sube ese precio.';

  @override
  String nicknameOwnedTakenOver(String weight) {
    return 'Alguien se quedó con el nombre aportando más trabajo (peso rival $weight). Refuérzalo para recuperarlo minando estrictamente más.';
  }

  @override
  String nicknameOwnedWeight(String weight) {
    return 'Peso de protección $weight';
  }

  @override
  String get nicknameTopUp => 'Reforzar (minar más)';

  @override
  String get nicknameClaimed => 'Nombre publicado';

  @override
  String get nicknameNotFound => 'No se encontró el nombre en la red';

  @override
  String get nicknameIsSelf => 'Ese nombre apunta a ti';

  @override
  String get nicknameOwnerChanged =>
      'Este nombre ha cambiado de dueño en la red. El contacto sigue apuntando a la persona que añadiste.';

  @override
  String get settingsDevices => 'Mis dispositivos';

  @override
  String get settingsDevicesHint =>
      'Vincula, revisa o revoca los dispositivos que comparten esta identidad';

  @override
  String get devicesThisDevice => 'Este dispositivo';

  @override
  String get devicesNoGroup => 'Todavía no hay otros dispositivos vinculados';

  @override
  String get devicesLinkNew => 'Vincular un dispositivo nuevo';

  @override
  String get devicesJoinExisting => 'Unirse a un dispositivo existente';

  @override
  String get devicesPairQrHint =>
      'Elige Escanear en el nuevo dispositivo.\nEscanea este QR o pega el código de vinculación.';

  @override
  String get devicesPairLanUnavailable =>
      'Código no disponible. Vuelve a abrir la pantalla o elige Escanear.';

  @override
  String get devicesPairCannotReach =>
      'El dispositivo no responde. Comprueba la conexión a Veil o a la red local y vuelve a escanear el QR.';

  @override
  String get devicesPairQrExpires =>
      'Este código caduca en 10 minutos. Vuelve a abrir esta pantalla si caduca.';

  @override
  String devicesPairRequest(String device, String code) {
    return 'El teléfono $device solicita acceso. Código de comparación: $code';
  }

  @override
  String get devicesPairCompare =>
      'Compara los códigos de ambos dispositivos. Si coinciden, confirma la vinculación.';

  @override
  String get devicesPairCodesMatch =>
      'Los códigos de ambos dispositivos coinciden';

  @override
  String get devicesPairTabShow => 'Mostrar QR';

  @override
  String get devicesPairTabScan => 'Escanear';

  @override
  String get devicesPairReplyHint =>
      'Tras la aprobación, escanea el QR de respuesta del otro dispositivo o pega su código aquí.';

  @override
  String get devicesPairReplyScan => 'Escanear QR de respuesta';

  @override
  String get devicesPairSending =>
      'Solicitud aprobada. Esperando a que el teléfono reciba la configuración; luego se enviará el historial cifrado.';

  @override
  String get devicesPairManualFallback =>
      'Si el teléfono no recibió la configuración';

  @override
  String get devicesPairScanHint =>
      'En el otro dispositivo abre\nMis dispositivos → Vincular nuevo dispositivo.\nEscanea el QR o pega el código.';

  @override
  String get devicesPairScan => 'Escanear QR del dispositivo';

  @override
  String devicesPairWait(String code) {
    return 'Código de verificación: $code. Compáralo en ambos dispositivos y confirma en el otro.';
  }

  @override
  String get devicesPhrase => 'Frase de recuperación';

  @override
  String get devicesPhraseHint =>
      'La frase descifra la clave soberana solo para esta acción. No se guarda.';

  @override
  String get devicesRecoveryCode => 'Código de recuperación';

  @override
  String get devicesRecoveryCodeHint =>
      'El código descifra el certificado de recuperación solo para esta acción. No se guarda.';

  @override
  String get devicesTargetInvite => 'Invitación del nuevo dispositivo';

  @override
  String get devicesTargetInviteHint =>
      'Elige Mostrar QR en el nuevo dispositivo.\nEscanea su QR o pega la invitación.';

  @override
  String get devicesShowMyInvite =>
      'En el otro dispositivo abre\nMis dispositivos → Vincular nuevo dispositivo.\nElige Escanear y escanea este QR o pega la invitación copiada.';

  @override
  String get devicesPrepare => 'Preparar el enlace seguro';

  @override
  String get devicesHistoryHeavyMedia =>
      'Descargar también los archivos pesados del historial';

  @override
  String get devicesHistoryHeavyMediaHint =>
      'Los archivos que superan tu límite de descarga automática llegarán con el historial durante las próximas 24 horas. Desactivado: quedan como enlaces y se descargan al abrirlos.';

  @override
  String get devicesAdoptionQrTitle => 'Escanea esto en el dispositivo nuevo';

  @override
  String get devicesAdoptionQrHint =>
      'Mantén esta pantalla abierta. En el dispositivo nuevo, escanea o pega este código. Cuando esté listo, envía la configuración cifrada desde aquí.';

  @override
  String get browserLinkQr => 'Mostrar secuencia QR para el navegador';

  @override
  String get browserLinkQrHint =>
      'Escanea la respuesta en el navegador. Mantén la cámara frente a esta pantalla hasta que lea todas las partes.';

  @override
  String get devicesQrTooLarge =>
      'Este código es demasiado largo para mostrarse como código QR. Cópialo y pégalo en el otro dispositivo, o envía la configuración cifrada por la red.';

  @override
  String get devicesSendSetup =>
      'El dispositivo nuevo está listo: enviar configuración';

  @override
  String get devicesSetupSent => 'Configuración cifrada enviada';

  @override
  String get devicesJoinToken => 'Código de vinculación';

  @override
  String get devicesWaitTitle => 'Listo para recibir';

  @override
  String get devicesWaitHint =>
      'En el dispositivo existente, pulsa «enviar configuración». Esta pantalla terminará automáticamente.';

  @override
  String get devicesJoined => 'Dispositivo vinculado';

  @override
  String get devicesInvalidToken =>
      'Código de configuración no válido o que no coincide';

  @override
  String get devicesExpiredToken => 'Este código de configuración ha caducado';

  @override
  String get devicesRevoke => 'Revocar dispositivo';

  @override
  String get devicesSecretDidNotFit =>
      'Ese secreto no abrió esta identidad. Comprueba si falta o sobra una palabra y si hay una errata: los espacios y las mayúsculas no importan.';

  @override
  String devicesPhraseWordCount(int count, int total) {
    return '$count de $total palabras';
  }

  @override
  String get onboardCertFreshTitle => 'Guarda el acceso a tu identidad';

  @override
  String get onboardCodeRandom => 'Aleatorio';

  @override
  String get onboardCodeCustom => 'Mi código';

  @override
  String get onboardCodeNone => 'Sin código';

  @override
  String get onboardCodeRepeat => 'Repite el código de recuperación';

  @override
  String get onboardCodeMismatch => 'Los códigos no coinciden';

  @override
  String get onboardCodeRules =>
      'Al menos 12 caracteres y hasta 256 bytes. No se puede restablecer.';

  @override
  String get onboardCodeSaved =>
      'Tu código de recuperación protege este certificado.';

  @override
  String get onboardUseFile => 'Usar certificado sin código';

  @override
  String get onboardLocalPassword =>
      'Esta contraseña abre la aplicación en este dispositivo.\nNo sustituye al código de recuperación.';

  @override
  String get onboardCertFreshWhy =>
      'Guarda el certificado. Si usas un código de recuperación, guárdalo por separado.';

  @override
  String get onboardCertFreshFailed =>
      'No se pudo crear la identidad en este dispositivo, así que no se creó ninguna. No se ha escrito nada. Vuelve e inténtalo de nuevo; si sigue fallando, esta compilación no alcanza el componente que fabrica las claves.';

  @override
  String get onboardCertFreshMustSave =>
      'Guarda primero el certificado en un fichero. Solo existe en esta pantalla, y nada más puede restaurar esta identidad.';

  @override
  String get onboardCertTitle =>
      'Una forma de volver si pierdes todos los dispositivos';

  @override
  String get onboardCertWhy =>
      'Esta identidad la nombra una clave de dos mitades. Tus 24 palabras fijan una; la otra se sortea al azar y solo existe en el certificado de recuperación. Las palabras por sí solas NO devuelven esta dirección: restaurar sin el certificado da otra identidad, y nadie que te conozca podrá alcanzarla. Crea el certificado ahora.';

  @override
  String get onboardCertRolePhrase =>
      'Las 24 palabras son la mitad de la clave y la contraseña del certificado. Por sí solas restauran OTRA identidad, no esta.';

  @override
  String get onboardCertRoleFile =>
      'El certificado es la única copia completa de la clave. Solo él recupera la dirección que tienen tus contactos.';

  @override
  String get onboardCertRoleCode =>
      'El código desbloquea el certificado. Guárdalo APARTE del archivo: juntos son la identidad entera.';

  @override
  String get onboardCertCreate => 'Crear el certificado';

  @override
  String get onboardCertSkip => 'Ahora no';

  @override
  String get onboardCertContinue => 'Listo: continuar';

  @override
  String get onboardCertLater =>
      'Puedes hacerlo más tarde en Ajustes → Dispositivos → «Crear certificado de recuperación». Te pedirá las 24 palabras que guardaste. Mientras no exista un certificado, perder todos los dispositivos pierde esta identidad: las palabras solas no la recuperan.';

  @override
  String get onboardCertFailed =>
      'No se pudo crear el certificado. Puedes crear uno más tarde en Ajustes → Dispositivos.';

  @override
  String get onboardCertNotSavedYet =>
      'Guarda el archivo antes de continuar. Solo existe en esta pantalla y es la única copia de la mitad de tu clave.';

  @override
  String get onboardRestoreCertificateBody =>
      'Tu identidad conserva su dirección. Para recuperar los chats necesitas un archivo de respaldo u otro dispositivo.';

  @override
  String get onboardRestorePickCertificate =>
      'Elegir el archivo del certificado';

  @override
  String get onboardRestoreCertificateFromFile => 'Elegido de un fichero';

  @override
  String get onboardRestoreCertificateAnother => 'Elegir otro';

  @override
  String onboardRestoreCertificateChosen(String id) {
    return 'Certificado de la identidad $id…';
  }

  @override
  String get onboardRestoreCodeLabel => 'Código de recuperación';

  @override
  String get onboardRestoreCodeHint =>
      'Introduce tu propio código o el generado por xVeil.';

  @override
  String get onboardRestorePasteCertificate => 'O pega el certificado';

  @override
  String get onboardRestorePasteCertificateHint =>
      'Texto que empieza por xveil-recovery:v1: o xveil-recovery:v2: — los saltos de línea y una etiqueta delante no estorban.';

  @override
  String get onboardRestoreCodeRefused =>
      'El código no funciona. Comprueba el código y el certificado.';

  @override
  String get onboardRestoreCertificateSubmit =>
      'Restaurar desde el certificado';

  @override
  String get onboardRestoreCertificateBad =>
      'Ese archivo no es un certificado de recuperación de xVeil, o está dañado.';

  @override
  String get onboardContainerInUse =>
      'Esta contraseña abre un contenedor que ya está en este dispositivo, con una identidad dentro. Vuelve y elige «Abrir un contenedor que ya está en este dispositivo»: configurar encima reemplazaría esa identidad y no se podría recuperar.';

  @override
  String get onboardOpenExisting =>
      'Abrir un contenedor que ya está en este dispositivo';

  @override
  String get onboardOpenExistingSub =>
      'Si la configuración se empezó de cero, los datos siguen aquí y su contraseña sigue abriéndolos';

  @override
  String get onboardOpenExistingBody =>
      'Al abrir la pantalla de creación o recuperación de identidad, tus datos se conservan.\nIntroduce la contraseña del contenedor que ya está en este dispositivo.\nSi el contenedor no existe o la contraseña es incorrecta, no se abrirá nada.\nEsta pantalla no revela si existe una identidad ni si se puede abrir.';

  @override
  String get onboardOpenExistingSubmit => 'Abrir';

  @override
  String get onboardOpenExistingFailed =>
      'Esa contraseña no abrió nada en este dispositivo.';

  @override
  String get onboardRestoreFromArchive => 'Restaurar desde un archivo';

  @override
  String get onboardRestoreFromArchiveSub =>
      'Un archivo que esta identidad escribió en otro dispositivo, con la identidad dentro';

  @override
  String get onboardArchiveTitle => 'Volver a ser este dispositivo';

  @override
  String get onboardArchiveBody =>
      'Elige el archivo que exportaste con «Incluir identidad». Esta instalación toma la identidad ahora; las conversaciones y los archivos se fusionan después, desde el mismo archivo.';

  @override
  String get onboardArchivePick => 'Elegir el archivo';

  @override
  String onboardArchiveChosen(String id, String when) {
    return 'Identidad $id…, escrito el $when';
  }

  @override
  String get onboardArchiveNoIdentity =>
      'Este archivo no lleva identidad. Restaura con tu certificado o tus 24 palabras y luego fusiona este archivo en Ajustes → Transferencia de datos.';

  @override
  String get onboardArchiveBad =>
      'Ese archivo no es un archivo de xVeil, o está dañado.';

  @override
  String get onboardArchivePasswordLabel => 'Contraseña del archivo';

  @override
  String get onboardArchiveSecretPhrase => 'Las 24 palabras de esta identidad';

  @override
  String get onboardArchiveSecretWhy =>
      'El archivo lleva la clave de identidad cerrada. Este es el secreto que la abre, no la contraseña del archivo, que solo desenvuelve el fichero.';

  @override
  String get onboardArchiveNoCredential =>
      'Este archivo solo contiene la clave del dispositivo. Si el dispositivo original tenía una clave de identidad separada, el archivo no recuperará esa identidad. Comprueba que es la dirección que esperas o restaura desde el certificado de recuperación.';

  @override
  String get onboardArchiveIdentityMismatch =>
      'La dirección del archivo no coincide con la configuración del dispositivo o con las credenciales de recuperación. Este archivo no restaurará la identidad indicada. Elige otro archivo o restaura desde el certificado de recuperación.';

  @override
  String onboardArchiveLegacyOwner(String address) {
    return 'Este archivo antiguo identifica el dispositivo, no la identidad. Las credenciales de recuperación abren la identidad con dirección $address. Continúa solo si es la identidad que querías recuperar.';
  }

  @override
  String get onboardArchiveUnlock => 'Abrir este archivo';

  @override
  String get onboardArchiveContinue => 'Tomar la identidad de este archivo';

  @override
  String get onboardArchiveMergeLater =>
      'Tus conversaciones aún no están aquí. Abre Ajustes → Cuenta → Transferencia de datos → Importar y elige el mismo archivo para fusionarlas.';

  @override
  String devicesRevokeTitle(String device) {
    return 'Revoke $device?';
  }

  @override
  String get devicesRelinkRevoked =>
      'Este dispositivo fue revocado. Su clave antigua ya no es de confianza: restablece el dispositivo y vincúlalo con una clave nueva.';

  @override
  String get devicesRevokeKeyStillCertified =>
      'No revocado: el documento de identidad aún certifica la clave de este dispositivo. Inténtalo de nuevo con la credencial propietaria de la identidad.';

  @override
  String get devicesRevokeFailed =>
      'No se pudo completar la revocación del dispositivo.';

  @override
  String get devicesRevokePublishFailed =>
      'El dispositivo se eliminó de la lista local. No se pudo confirmar la publicación de la revocación.';

  @override
  String get devicesIdentityRefreshTimedOut =>
      'Se agotó el tiempo de espera para que el nodo confirmara el documento de identidad. Inténtalo de nuevo.';

  @override
  String get devicesDocumentNotAmended =>
      'No vinculado: no se pudo actualizar el documento de identidad, así que el dispositivo quedó fuera. Inténtalo con la credencial propietaria de esta identidad.';

  @override
  String get devicesOperationFailed =>
      'No se pudo completar la vinculación del dispositivo';

  @override
  String get devicesCancelPending => 'Cancelar la espera';

  @override
  String get devicesRecoverySection => 'Todos los dispositivos perdidos';

  @override
  String get devicesCreateRecovery => 'Crear certificado de recuperación';

  @override
  String get devicesCreateRecoveryHint =>
      'Conserva el mismo ID de nodo soberano si se pierden todos los dispositivos vinculados';

  @override
  String get devicesRecover => 'Recuperar el registro de dispositivos';

  @override
  String get devicesRecoverHint =>
      'Usa un certificado y su código de recuperación, guardado aparte, en un registro nuevo';

  @override
  String get devicesCertificate => 'Certificado de recuperación';

  @override
  String get devicesCertificateHint =>
      'Pega el certificado completo (v1 o v2).';

  @override
  String get devicesCertificateReady => 'Certificado de recuperación creado';

  @override
  String get devicesCertificateWarning =>
      'Quien tenga ambos valores controla tu identidad soberana de dispositivo. Guarda el certificado y el código por separado. El código solo se muestra ahora.';

  @override
  String get devicesCopyCertificate => 'Copiar certificado';

  @override
  String get devicesSaveCertificateInFolder => 'Elegir carpeta y guardar .xvrc';

  @override
  String get devicesSaveCertificate => 'Guardar en un archivo';

  @override
  String get devicesNoBackupTitle => 'Comprueba la copia del certificado';

  @override
  String get devicesRosterUnavailable =>
      'No se pudo cargar la lista de dispositivos.';

  @override
  String get deviceDelegationExpiredHeadline =>
      'La credencial ha caducado según el reloj del dispositivo';

  @override
  String get deviceDelegationExpiredDetail =>
      'Según el reloj de este dispositivo, la credencial de pertenencia a la identidad ha caducado. Compruebe primero la fecha y la hora. Si son correctas, incluso los nodos accesibles rechazarán una credencial caducada. Para renovarla, introduzca el secreto de recuperación de la identidad, no la contraseña de desbloqueo.';

  @override
  String get deviceDelegationClockChangedTitle =>
      'Comprueba la fecha y la hora';

  @override
  String get deviceDelegationClockChangedBody =>
      'El reloj podía estar mal al iniciar la aplicación. Comprueba la fecha y la hora antes de renovar. Si son incorrectas, cancela la renovación, ajusta el reloj y reinicia xVeil.';

  @override
  String get deviceDelegationClockConfirm => 'Confirmar fecha y hora';

  @override
  String get deviceDelegationNotYetValidHeadline =>
      'La credencial del dispositivo aún no es válida';

  @override
  String get deviceDelegationNotYetValidDetail =>
      'Según el reloj de este dispositivo, la credencial firmada aún no ha entrado en vigor. Compruebe la fecha y la hora; active la sincronización automática del reloj si está disponible. Corrija el reloj antes de renovar la credencial.';

  @override
  String get deviceDelegationUnavailableHeadline =>
      'No se puede comprobar la credencial del dispositivo';

  @override
  String get deviceDelegationTimeUnavailableHeadline =>
      'No se ha confirmado la hora del certificado';

  @override
  String get deviceDelegationTimeUnavailableDetail =>
      'Veil espera un intervalo de tiempo verificado para comprobar el certificado del dispositivo. Volverá a intentarlo automáticamente.';

  @override
  String get deviceDelegationUnavailableDetail =>
      'No se pudo leer ni verificar la credencial de esta identidad y dispositivo. Esto no demuestra que los nodos de la red sean inaccesibles. Revisa Mis dispositivos.';

  @override
  String get identityMaterialUnavailableDetail =>
      'No se pudieron reconstruir los datos guardados de la identidad. El nodo no se ha iniciado para evitar que se conecte con otra dirección. Conserva los datos locales y recupera la identidad desde su archivo guardado o certificado de recuperación.';

  @override
  String get deviceDelegationRecoveryUnavailable =>
      'No se pudieron leer los datos de recuperación de la identidad. Revísalos antes de intentar renovar la credencial.';

  @override
  String get deviceDelegationRenewedRestart =>
      'La credencial renovada se ha guardado, pero el nodo en ejecución no la ha confirmado. Reinicia xVeil para aplicarla.';

  @override
  String get devicesDelegationExpiringTitle =>
      'Este dispositivo necesita renovarse';

  @override
  String get devicesDelegationExpiringBody =>
      'Su certificado de pertenencia caduca pronto. Introduce tu secreto una vez y se renueva: el dispositivo conserva su clave y su dirección.';

  @override
  String get devicesRenewNow => 'Renovar';

  @override
  String get devicesRenewed =>
      'Renovado. Se vuelve a responder por este dispositivo.';

  @override
  String get devicesRenewFailed =>
      'No se pudo renovar. Comprueba el secreto e inténtalo de nuevo.';

  @override
  String get devicesNoBackupBody =>
      'Este dispositivo no tiene constancia de que se haya guardado el certificado en un archivo. Si ya lo tienes, comprueba el archivo y el código guardado por separado. De lo contrario, toca aquí para guardar el certificado.';

  @override
  String get devicesCertificateSaved =>
      'Guardado. Conserva el código de recuperación o la contraseña por separado del certificado.';

  @override
  String get devicesLoadCertificate => 'Cargar desde un archivo';

  @override
  String get devicesCopyCode => 'Copiar código de recuperación';

  @override
  String devicesCertificateCopiedClears(int seconds) {
    return 'Certificado copiado. El portapapeles se borrará en $seconds segundos.';
  }

  @override
  String devicesCodeCopiedClears(int seconds) {
    return 'Código de recuperación copiado. El portapapeles se borrará en $seconds segundos.';
  }

  @override
  String devicesTokenCopiedClears(int seconds) {
    return 'Token de configuración copiado. El portapapeles se borrará en $seconds segundos.';
  }

  @override
  String get devicesRecovered =>
      'Registro de dispositivos recuperado con el mismo ID de nodo soberano';

  @override
  String get devicesFreshRegistryRequired =>
      'La recuperación requiere un registro de dispositivos nuevo';

  @override
  String get actionReject => 'Reject';

  @override
  String cloudDocumentInvites(int count) {
    return 'Invitaciones a documentos compartidos ($count)';
  }

  @override
  String cloudDocumentInviteFrom(String sender) {
    return 'Invitación de $sender';
  }

  @override
  String cloudDocumentInviteKind(String kind) {
    return 'Documento $kind cifrado · inactivo hasta que se acepte';
  }

  @override
  String get cloudDocumentAdopted => 'Documento compartido añadido';

  @override
  String get cloudDocumentReplaceHistoryTitle =>
      '¿Reemplazar la versión local?';

  @override
  String get cloudDocumentReplaceHistoryBody =>
      'La invitación no contiene todos los cambios guardados en este dispositivo. Cancela para conservar la versión local y copiar los datos importantes antes de aceptarla. Al reemplazarla se perderán estos cambios locales.';

  @override
  String get cloudDocumentReplaceHistory => 'Reemplazar versión local';

  @override
  String get cloudRichGrantSuspended =>
      'Cambió el acceso o el estado guardado. El borrador sin guardar sigue aquí; cópialo antes de cerrar.';

  @override
  String get cloudDocumentAdoptFailed => 'No se pudo verificar la invitación';

  @override
  String get cloudDocumentRejected => 'Invitación eliminada';

  @override
  String get cloudSharedNew => 'Nuevo documento compartido';

  @override
  String cloudSharedDocuments(int count) {
    return 'Documentos compartidos ($count)';
  }

  @override
  String cloudSharedDocument(String kind, String id) {
    return 'Shared $kind · $id';
  }

  @override
  String cloudSharedMembers(int count, int epoch, String role) {
    return '$count members · epoch $epoch · $role';
  }

  @override
  String get cloudSharedPickContact => 'Invitar a un contacto aceptado';

  @override
  String get cloudSharedRole => 'Rol en el documento';

  @override
  String get cloudSharedRoleOwner => 'Owner';

  @override
  String get cloudSharedRoleEditor => 'Editor';

  @override
  String get cloudSharedRoleViewer => 'Viewer';

  @override
  String get cloudSharedCreated =>
      'Documento compartido creado e invitación en cola';

  @override
  String get cloudSharedRecoveredSnapshot =>
      'No se pudo confirmar el estado guardado actual. La versión guardada legible se muestra solo para lectura. Inténtalo de nuevo.';

  @override
  String get cloudSharedReadFailed =>
      'No se pudieron leer los documentos compartidos guardados. Inténtalo de nuevo.';

  @override
  String get cloudSharedFailed =>
      'No se pudo actualizar el documento compartido';

  @override
  String get cloudSharedPartial =>
      'Guardado localmente, pero el envío no se puso en cola para todos los miembros';

  @override
  String get cloudSharedAddMember => 'Añadir miembro';

  @override
  String get cloudSharedRevoke => 'Revocar acceso';

  @override
  String cloudSharedRevokeTitle(String member) {
    return '¿Revocar el acceso de $member?';
  }

  @override
  String get cloudSharedRotate => 'Rotar la clave de cifrado';

  @override
  String get cloudSharedRotateTitle =>
      '¿Rotar la clave del documento para todos los miembros?';

  @override
  String get cloudSharedCompact => 'Compactar el historial';

  @override
  String get cloudSharedCompactTitle =>
      '¿Pedir a los editores actuales que confirmen el estado sincronizado exacto y sustituir después automáticamente el historial cifrado antiguo por un punto de control firmado? Los editores sin conexión retrasarán la compactación de forma segura. Se conservan el contenido actual, el acceso y la continuidad de la edición.';

  @override
  String get cloudSharedResend => 'Reenviar invitación';

  @override
  String get cloudSharedQueued => 'Actualización en cola';

  @override
  String get cloudRichTitle => 'Nota compartida';

  @override
  String get cloudRichCollaborative => 'Edición colaborativa cifrada';

  @override
  String get cloudRichReadOnly => 'Acceso de solo lectura';

  @override
  String get cloudRichManage => 'Miembros y acceso';

  @override
  String get cloudRichSave => 'Save';

  @override
  String get cloudRichSaved => 'Nota compartida guardada y en cola';

  @override
  String get cloudRichFailed => 'No se pudo actualizar la nota compartida';

  @override
  String get cloudRichHint => 'Escribid juntos…';

  @override
  String get cloudRichRemotePending =>
      'Llegó un cambio remoto mientras editabas. Al guardar se conservan ambos cambios.';

  @override
  String get cloudRichRecovered =>
      'Una edición sin conexión sobrevivió a un borrado simultáneo y se ha recuperado aquí.';

  @override
  String get cloudRichInvalid =>
      'Una edición autenticada pero no válida se mantuvo inerte.';

  @override
  String get cloudRichDelete => 'Eliminar la versión visible';

  @override
  String get cloudRichDeleteTitle => '¿Eliminar la versión visible aquí?';

  @override
  String get cloudRichDeleteBody =>
      'Este borrado cubre solo los cambios ya visibles en este dispositivo. Una edición simultánea sin conexión se conserva y reaparecerá para revisión en lugar de perderse.';

  @override
  String get cloudRichDeleted =>
      'Versión visible eliminada; las ediciones simultáneas siguen siendo recuperables';

  @override
  String get cloudRichBold => 'Bold';

  @override
  String get cloudRichItalic => 'Italic';

  @override
  String get cloudRichUnderline => 'Underline';

  @override
  String get cloudRichStrike => 'Strikethrough';

  @override
  String get cloudRichCode => 'Código en línea';

  @override
  String get cloudRichParagraph => 'Paragraph';

  @override
  String get cloudRichHeading1 => 'Heading 1';

  @override
  String get cloudRichHeading2 => 'Heading 2';

  @override
  String get cloudRichQuote => 'Quote';

  @override
  String get cloudRichBullet => 'Bullet';

  @override
  String get cloudRichCodeBlock => 'Bloque de código';

  @override
  String get cloudSharedPickKind => 'Tipo de documento compartido';

  @override
  String get cloudKindNote => 'Note';

  @override
  String get cloudKindTasks => 'Lista de tareas';

  @override
  String get cloudKindCalendar => 'Calendar';

  @override
  String get cloudKindFiles => 'Carpeta compartida';

  @override
  String get cloudTasksTitle => 'Tareas compartidas';

  @override
  String get cloudCalendarTitle => 'Calendario compartido';

  @override
  String get cloudCollectionCollaborative => 'Colección colaborativa cifrada';

  @override
  String get cloudCollectionEmptyTasks => 'Todavía no hay tareas';

  @override
  String get cloudCollectionEmptyEvents => 'Todavía no hay eventos';

  @override
  String get cloudTaskAdd => 'Añadir tarea';

  @override
  String get cloudTaskEdit => 'Editar tarea';

  @override
  String get cloudTaskTitle => 'Task';

  @override
  String get cloudTaskNotes => 'Notes';

  @override
  String get cloudTaskDue => 'Fecha límite';

  @override
  String get cloudTaskNoDue => 'Sin fecha límite';

  @override
  String get cloudEventAdd => 'Añadir evento';

  @override
  String get cloudEventEdit => 'Editar evento';

  @override
  String get cloudEventTitle => 'Event';

  @override
  String get cloudEventStart => 'Starts';

  @override
  String get cloudEventEnd => 'Ends';

  @override
  String get cloudEventAllDay => 'Todo el día';

  @override
  String get cloudEventLocation => 'Location';

  @override
  String get cloudCollectionDelete => 'Delete';

  @override
  String cloudCollectionDeleteTitle(String title) {
    return 'Delete \"$title\"?';
  }

  @override
  String get cloudCollectionSaved => 'Cambio guardado y en cola';

  @override
  String get cloudCollectionFailed =>
      'No se pudo actualizar esta colección compartida';

  @override
  String get cloudCollectionInvalidRange =>
      'El evento debe terminar después de empezar';

  @override
  String get cloudCollectionInvalid =>
      'Un cambio autenticado pero no válido se mantuvo inerte.';

  @override
  String get spaceRulesTitle => 'Normas de la comunidad';

  @override
  String get spaceRulesEmpty =>
      'Esta comunidad todavía no ha publicado normas.';

  @override
  String get spaceRulesPublish => 'Publicar normas';

  @override
  String spaceRulesPublishVersion(int version) {
    return 'Publicar la versión $version de las normas';
  }

  @override
  String get spaceRulesFullText => 'Normas completas';

  @override
  String get spaceRulesSummary => 'Resumen breve';

  @override
  String get spaceRulesEffectiveDate => 'Fecha de entrada en vigor';

  @override
  String spaceRulesEffective(String date) {
    return 'Effective $date';
  }

  @override
  String spaceRulesVersion(int version) {
    return 'Version $version';
  }

  @override
  String get spaceRulesAccept => 'Aceptar las normas';

  @override
  String get spaceRulesAccepted => 'Normas aceptadas';

  @override
  String get spaceRulesAcceptanceRequired =>
      'Revisa y acepta las normas vigentes';

  @override
  String get spaceRulesHistory => 'Versiones anteriores';

  @override
  String get spaceModerationTitle => 'Moderation';

  @override
  String get spaceModerationEmpty =>
      'No se ha registrado ninguna acción de moderación.';

  @override
  String get spaceModerationAdd => 'Nueva acción de moderación';

  @override
  String get spaceModerationTarget => 'Member';

  @override
  String get spaceModerationAction => 'Action';

  @override
  String get spaceModerationReason => 'Reason';

  @override
  String get spaceModerationDuration => 'Duration';

  @override
  String get spaceModerationNoExpiry => 'Hasta que se revoque';

  @override
  String get spaceModerationOneHour => '1 hour';

  @override
  String get spaceModerationOneDay => '24 hours';

  @override
  String get spaceModerationOneWeek => '7 days';

  @override
  String get spaceModerationActive => 'Active';

  @override
  String get spaceModerationExpired => 'Expired';

  @override
  String get spaceModerationRevoked => 'Revoked';

  @override
  String get spaceModerationRevoke => 'Revocar la acción';

  @override
  String get spaceModerationRevokeReason => 'Motivo de la revocación';

  @override
  String get spaceModerationWarning => 'Warning';

  @override
  String get spaceModerationDeleteMessage => 'Eliminar el mensaje';

  @override
  String get spaceModerationDeletePost => 'Eliminar la publicación';

  @override
  String get spaceModerationRestrictPublishing =>
      'Restringir temporalmente las publicaciones';

  @override
  String get spaceModerationRestrictMessages => 'Impedir el envío de mensajes';

  @override
  String get spaceModerationRestrictVoice =>
      'Impedir la entrada a los canales de voz';

  @override
  String get spaceModerationMute => 'Silenciar mensajes y voz';

  @override
  String get spaceModerationTimeout => 'Timeout';

  @override
  String get spaceModerationTemporaryBan => 'Expulsión temporal';

  @override
  String get spaceModerationPermanentBan => 'Expulsión permanente';

  @override
  String spaceModerationUntil(String date) {
    return 'Until $date';
  }

  @override
  String get spaceModerationAppealsTitle => 'Apelaciones de moderación';

  @override
  String get spaceModerationAppealAction => 'Appeal';

  @override
  String get spaceModerationAppealDialogTitle =>
      'Apelar la acción de moderación';

  @override
  String get spaceModerationAppealText =>
      'Explica por qué debería revisarse esta acción';

  @override
  String get spaceModerationAppealSent => 'Apelación enviada';

  @override
  String get spaceModerationAppealPending => 'Pendiente de revisión';

  @override
  String get spaceModerationAppealRejected => 'Apelación rechazada';

  @override
  String get spaceModerationAppealRevoked => 'Acción revocada tras la revisión';

  @override
  String get spaceModerationAppealAcknowledged =>
      'Apelación aceptada; el contenido eliminado no se puede restaurar';

  @override
  String spaceModerationAppealFrom(String node) {
    return 'Apelación de $node';
  }

  @override
  String get spaceModerationAppealReview => 'Revisar la apelación';

  @override
  String get spaceModerationAppealDecisionReason =>
      'Explicación de la decisión';

  @override
  String get spaceModerationAppealDecisionReject => 'Mantener la acción';

  @override
  String get spaceModerationAppealDecisionRevoke => 'Revocar la acción';

  @override
  String get spaceModerationAppealDecisionAcknowledge =>
      'Aceptar sin restaurar';

  @override
  String get spaceAbuseReportAction => 'Report';

  @override
  String get spaceAbuseReportDialogTitle => 'Report a violation';

  @override
  String get spaceAbuseReportCategory => 'Motivo de la denuncia';

  @override
  String get spaceAbuseReportCategorySpam => 'Spam o fraude';

  @override
  String get spaceAbuseReportCategoryHarassment => 'Acoso o abuso';

  @override
  String get spaceAbuseReportCategoryViolence => 'Violencia o amenazas';

  @override
  String get spaceAbuseReportCategorySexualContent => 'Contenido sexual';

  @override
  String get spaceAbuseReportCategoryIllegalContent => 'Contenido ilegal';

  @override
  String get spaceAbuseReportCategoryMisinformation => 'Desinformación dañina';

  @override
  String get spaceAbuseReportCategoryOther => 'Other';

  @override
  String get spaceAbuseReportDetails => 'Details (optional)';

  @override
  String get spaceAbuseReportDetailsRequired => 'Añade detalles si eliges Otro';

  @override
  String get spaceAbuseReportSent => 'Denuncia enviada a los moderadores';

  @override
  String get spaceAbuseReportsTitle => 'Reports';

  @override
  String spaceAbuseReportFrom(String node) {
    return 'Denuncia de $node';
  }

  @override
  String get spaceAbuseReportPost => 'Publication';

  @override
  String get spaceAbuseReportComment => 'Comment';

  @override
  String get spaceAbuseReportOpenContent => 'Abrir el contenido';

  @override
  String get spaceAbuseReportReview => 'Revisar la denuncia';

  @override
  String get spaceAbuseReportDecisionReason => 'Explicación de la decisión';

  @override
  String get spaceAbuseReportDecisionDismiss => 'Desestimar la denuncia';

  @override
  String get spaceAbuseReportDecisionResolve => 'Marcar como resuelta';

  @override
  String get spaceAbuseReportDecisionRemove => 'Eliminar el contenido';

  @override
  String get spaceAbuseReportPending => 'Pendiente de revisión';

  @override
  String get spaceAbuseReportDismissed => 'No se encontró ninguna infracción';

  @override
  String get spaceAbuseReportResolved => 'Resolved';

  @override
  String get spaceAbuseReportRemoved => 'Contenido eliminado';

  @override
  String get profileTitle => 'Profiles';

  @override
  String get profileSettingsHint =>
      'Ejecuta una instalación aparte desde su propio contenedor';

  @override
  String get profileExplainer =>
      'Un perfil es una instalación aparte: su propio contenedor, su propia contraseña, sus propias identidades. No se comparte nada entre perfiles. Úsalo para mantener una versión de prueba lejos de tus datos reales.';

  @override
  String get profileDefaultName => 'Default (production)';

  @override
  String get profileRunningNow => 'En ejecución ahora';

  @override
  String get profileChoiceNotSaved =>
      'No se pudo guardar la elección de perfil.';

  @override
  String get profileRestartRequired => 'Reinicia xVeil para cambiar de perfil';

  @override
  String get profileSwitchNote =>
      'El perfil elegido se recuerda y se aplica en el próximo inicio. En escritorio también puedes pasar --profile <nombre>; en el móvil, define XVEIL_PROFILE antes de iniciar.';

  @override
  String get profileCreateTitle => 'Nuevo perfil';

  @override
  String get profileCreateFailed => 'No se pudo crear el perfil.';

  @override
  String get profileNameHint => 'por ejemplo: pruebas';

  @override
  String get profileNameRule =>
      'Minúsculas, dígitos, punto, guion y guion bajo. Hasta 32 caracteres.';

  @override
  String get profileRevealed => 'Perfiles desbloqueados';

  @override
  String get commonCreate => 'Create';

  @override
  String get folderSyncTitle => 'Sincronización de carpetas';

  @override
  String get folderSyncHint =>
      'Refleja una carpeta de este equipo en una carpeta de Almacenamiento';

  @override
  String get folderSyncEmpty =>
      'Todavía no se está reflejando ninguna carpeta.';

  @override
  String get folderSyncRegistryLoading =>
      'Leyendo la configuración guardada de sincronización…';

  @override
  String get folderSyncRegistryUnreadable =>
      'No se pudo leer la lista guardada de carpetas sincronizadas. No se escribieron cambios. Inténtalo de nuevo.';

  @override
  String get folderSyncHistoryUnreadable =>
      'No se pudo leer el historial de sincronización de esta carpeta. La sincronización está en pausa hasta que se pueda leer el historial.';

  @override
  String get folderSyncChangeFailed =>
      'No se pudo guardar el cambio de sincronización. Comprueba el almacenamiento e inténtalo de nuevo.';

  @override
  String get folderSyncAdd => 'Add a folder';

  @override
  String get folderSyncRunNow => 'Sincronizar ahora';

  @override
  String get folderSyncStopUnreadable =>
      '¿Dejar de sincronizar esta carpeta? Esta acción no elimina archivos locales ni de la nube. Se conservará el historial de sincronización ilegible. Puedes añadir la carpeta de nuevo como un par nuevo.';

  @override
  String get folderSyncRemove => 'Dejar de reflejar';

  @override
  String get folderSyncNever => 'Aún sin sincronizar';

  @override
  String folderSyncRefused(String reason) {
    return 'Stopped: $reason';
  }

  @override
  String get folderSyncConflictsTitle => 'Necesita tu decisión';

  @override
  String get folderSyncConflictExplain =>
      'Este archivo cambió aquí y en Almacenamiento a la vez. No se sobrescribió nada. Elige qué copia conservar y vuelve a sincronizar.';

  @override
  String get folderSyncKeepLocal => 'Conservar la de este equipo';

  @override
  String get folderSyncKeepCloud => 'Conservar la de Almacenamiento';

  @override
  String get folderSyncCloudRoot => 'Raíz de Almacenamiento';

  @override
  String get folderSyncBusy => 'Syncing…';

  @override
  String get folderSyncDeleteWarning =>
      'Si borras un archivo aquí, también se borra en Almacenamiento.';

  @override
  String get folderSyncNotAddedTitle => 'No se ha añadido la carpeta';

  @override
  String folderSyncNotAdded(String reason) {
    return '$reason. No se ha copiado nada ni ha cambiado nada en este equipo. Elige otra carpeta: una dentro de tu carpeta personal, en la que solo pueda escribir tu propia cuenta.';
  }

  @override
  String get folderSyncRefusedOverlap =>
      'se solapa con una carpeta que ya se está sincronizando';

  @override
  String folderSyncRefusedUnresolvable(String path, String detail) {
    return 'no se ha podido determinar la ubicación real de $path ($detail)';
  }

  @override
  String folderSyncRefusedUnreadable(String path) {
    return 'no se han podido leer los permisos de $path';
  }

  @override
  String get folderSyncAclReadRisk =>
      'Las cuentas indicadas tienen acceso a esta carpeta. Revisa quién puede ver los archivos sincronizados desde la nube.';

  @override
  String folderSyncWriteAccessDenied(String path) {
    return 'El sistema operativo denegó la escritura o eliminación de $path. Revisa los permisos de la carpeta y del archivo.';
  }

  @override
  String folderSyncWriteCannotVerify(String path) {
    return 'xVeil no pudo guardar o eliminar $path. Comprueba que la carpeta esté disponible y que tu cuenta pueda escribir en ella.';
  }

  @override
  String get folderSyncScanAccessDenied =>
      'El sistema operativo denegó el acceso a esta carpeta o a sus archivos de sincronización. Comprueba los permisos o consulta al administrador.';

  @override
  String get folderSyncScanUnavailable =>
      'xVeil no pudo abrir o verificar esta carpeta para sincronizarla. Comprueba que la carpeta y la unidad estén accesibles y vuelve a intentarlo.';

  @override
  String get folderSyncScanBusy =>
      'Otra operación está usando la carpeta. Vuelve a intentarlo cuando termine.';

  @override
  String get folderSyncScanRootChanged =>
      'La carpeta cambió durante la comprobación. Comprueba la ruta y vuelve a intentarlo.';

  @override
  String folderSyncReadAccessDenied(String path) {
    return 'El sistema operativo denegó la lectura de $path. Revisa los permisos del archivo o consulta a tu administrador.';
  }

  @override
  String folderSyncReadCannotVerify(String path) {
    return 'xVeil no pudo verificar la lectura segura de $path. Comprueba que la carpeta esté disponible y que el archivo esté dentro.';
  }

  @override
  String get folderSyncAclRisk =>
      'Las cuentas indicadas pueden cambiar los archivos de esta carpeta. Sus cambios se pueden sincronizar con la nube. Las eliminaciones no se propagarán para esta carpeta.';

  @override
  String get folderSyncAclAccept =>
      'Permitir la sincronización con estos permisos';

  @override
  String get folderSyncAclReview => 'Revisar los permisos de la carpeta';

  @override
  String get folderSyncRefusedPathChanged =>
      'Esta ruta apunta a otra carpeta. Para sincronizarla, elimina este par y vuelve a añadir la carpeta.';

  @override
  String folderSyncRefusedWritable(String path) {
    return 'otras cuentas de este equipo pueden escribir en $path, así que lo que se copie ahí podría redirigirse a otro sitio';
  }

  @override
  String get settingsCopyDiagnostics => 'Copiar informe de diagnóstico';

  @override
  String get settingsCopyDiagnosticsHint =>
      'Compilación de diagnóstico. Guarda en memoria etapas de inicio y contadores de red y llamadas hasta cerrar la aplicación. Incluye la hora actual del sistema al exportar. Sin mensajes, claves, direcciones ni nombres de archivos. Solo se envía manualmente.';

  @override
  String get settingsSaveDiagnostics => 'Guardar informe de diagnóstico';

  @override
  String get settingsDiagnosticsSaved => 'Informe de diagnóstico guardado';

  @override
  String get settingsDiagnosticsSaveFailed =>
      'No se pudo guardar el informe. Puede copiarlo.';

  @override
  String get settingsCopyErrors => 'Copiar informe de errores';

  @override
  String get settingsCopyErrorsHint =>
      'Un resumen JSON de los fallos recientes: solo tipos de error y ubicaciones en el código, sin texto de error, contactos ni identidad.';

  @override
  String settingsCopyErrorsDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count fallos',
      one: '1 fallo',
      zero: 'sin fallos registrados',
    );
    return 'Informe de errores copiado ($_temp0)';
  }

  @override
  String get errorLoadFailed => 'No se pudo cargar esto';

  @override
  String get errorLoadFailedHint =>
      'Los detalles están en Ajustes → Copiar informe de errores.';

  @override
  String get firstModelsTitle => 'Reconocimiento de voz y traducción';

  @override
  String firstModelsBody(String settings, String data) {
    return 'Descarga modelos para transcribir mensajes de voz y traducir conversaciones en tu dispositivo.\n\nTambién puedes descargarlos más tarde en $settings → $data.';
  }

  @override
  String get firstModelsLater => 'Más tarde';

  @override
  String get voiceModelDownload => 'Descargar el modelo de voz';

  @override
  String get voiceModelSize => '57 MB, una vez para toda la aplicación';

  @override
  String get voiceModelDownloading => 'Descargando el modelo de voz…';

  @override
  String get voiceModelFailed => 'Fallo en la descarga: toca para reintentar';

  @override
  String get voiceModelInstalled => 'Modelo de voz instalado';

  @override
  String get voiceModelRemove => 'Quitar el modelo de voz';

  @override
  String get voiceModelRemoveHint =>
      'Libera 57 MB. La transcripción deja de funcionar hasta que vuelvas a descargarlo.';

  @override
  String get modelBundleTranslate => 'Modelo de traducción';

  @override
  String get modelBundleSpeech => 'Modelo de voz';

  @override
  String get modelBundleDownload => 'Descargar';

  @override
  String get modelBundleInstall => 'Instalar';

  @override
  String get modelBundleInstalling => 'Instalando…';

  @override
  String get modelBundleInstalled => 'Instalado';

  @override
  String get modelBundleFailed => 'No se pudo instalar';

  @override
  String get modelBundleMissing => 'el archivo no está en este dispositivo';

  @override
  String get modelBundleTooLarge =>
      'el archivo es demasiado grande para instalarlo';

  @override
  String get modelBundleTrust =>
      'Un modelo decide lo que esta aplicación dice que otros escribieron. Instálalo solo de alguien en quien confíes.';

  @override
  String get voiceModelImport => 'Instalar desde un archivo…';

  @override
  String get voiceModelImportHint =>
      'Un archivo .veilaudio, si alguien ya lo descargó';

  @override
  String get translationModels => 'Idiomas de traducción';

  @override
  String get translationModelsNone => 'No hay idiomas instalados';

  @override
  String get translationModelsImport => 'Instalar desde un archivo…';

  @override
  String get translationModelsImporting => 'Instalando…';

  @override
  String get translationModelsFailed => 'No se pudo instalar este archivo';

  @override
  String get translationModelsRemove => 'Eliminar este idioma';

  @override
  String get translationModelsShare => 'Compartir archivo del modelo';

  @override
  String get translationModelsExport => 'Exportar .veiltranslate';

  @override
  String get translationModelsExported =>
      'Archivo del modelo guardado. Puedes enviarlo como archivo adjunto en un chat.';

  @override
  String get translationModelsExportFailed =>
      'No se pudo exportar el archivo del modelo';

  @override
  String get translationModelsHint =>
      'Obtén un archivo .veiltranslate de una versión de GitHub o de un contacto. Cada dirección necesita su propio archivo.';

  @override
  String get translationGithubTitle => 'Descargar idiomas de GitHub';

  @override
  String get translationGithubTileHint =>
      'Archivos .veiltranslate publicados en versiones de xVeil';

  @override
  String get translationGithubHint =>
      'Elige una dirección. Se comprueba el SHA-256 de la versión antes de instalar el archivo.';

  @override
  String get translationGithubEmpty =>
      'Aún no hay archivos .veiltranslate publicados en las versiones de xVeil. Puedes obtener uno de un contacto e instalarlo aquí.';

  @override
  String get translationGithubFailed =>
      'No se pudo cargar la lista de modelos de GitHub';

  @override
  String get translationGithubNoStorage =>
      'No hay espacio disponible para modelos en este dispositivo';

  @override
  String get translationGithubSourceLicense =>
      'Origen y licencia en las notas de la versión';

  @override
  String get translationGithubOpenFailed =>
      'No se pudo abrir la página de la versión';

  @override
  String get voiceModelResume => 'Continuar la descarga';

  @override
  String voiceModelResumeAt(int percent) {
    return '$percent % ya descargado';
  }

  @override
  String get voiceModelCancel => 'Stop';

  @override
  String get identityDamagedTitle =>
      'Este espacio se abrió, pero su identidad está dañada';

  @override
  String get identityDamagedBody =>
      'Tu contraseña era correcta: el contenedor se desbloqueó. Lo que hay donde debería estar tu identidad no se puede leer. Esta aplicación no continuará actuando como si fueras alguien nuevo.';

  @override
  String get identityDamagedUntouched =>
      'No se cambió ni se sobrescribió nada. Tus datos siguen en el contenedor exactamente como se encontraron.';

  @override
  String get identityDamagedBack => 'Volver a la pantalla de bloqueo';

  @override
  String get backupNotExcludedTitle =>
      'Este dispositivo podría estar copiando tus datos en su copia de seguridad';

  @override
  String backupNotExcludedBody(String reason) {
    return 'xVeil pide al sistema que mantenga su contenedor fuera de iCloud y de las copias de seguridad del equipo. En este dispositivo eso no surtió efecto ($reason). Tus datos siguen cifrados, pero una copia de seguridad podría revelar que esta aplicación guarda una identidad, y esa copia podría atacarse lejos de tu teléfono. Desactivar la copia de seguridad de xVeil en los ajustes del sistema lo evita.';
  }

  @override
  String devicesLastSeen(String when) {
    return 'Visto por última vez $when';
  }

  @override
  String get devicesNeverSeen =>
      'Este dispositivo aún no registra ninguna conexión';

  @override
  String get devicesPairRestartFailed =>
      'No se pudieron vincular los dispositivos: el teléfono no inició con la identidad vinculada. Abre la aplicación en el teléfono y vuelve a intentarlo.';

  @override
  String get devicesAwayLong =>
      'Lleva mucho tiempo ausente: conviene desvincularlo';

  @override
  String devicesUnlinkOfferTitle(String device) {
    return '$device lleva más de un mes sin conectarse';
  }

  @override
  String get devicesUnlinkOfferBody =>
      'Si ya no existe, desvincúlalo: su clave dejará de aceptarse y no se le enviará nada más. Los mensajes que lo esperan se descartarán.';

  @override
  String get devicesUnlinkAction => 'Desvincular';

  @override
  String settingsDevicesUnlinkOffer(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count dispositivos llevan más de un mes ausentes: se pueden desvincular',
      one: '1 dispositivo lleva más de un mes ausente: se puede desvincular',
    );
    return '$_temp0';
  }

  @override
  String get callNotificationIncoming => 'Llamada xVeil entrante';

  @override
  String get callNotificationDialing => 'Llamando con xVeil';

  @override
  String get callNotificationActive => 'Llamada xVeil en curso';

  @override
  String get callNotificationGroupIncoming => 'Llamada grupal xVeil entrante';

  @override
  String get callNotificationGroup => 'Llamada grupal xVeil';

  @override
  String get chatListWantsToConnect => 'quiere conectar';

  @override
  String get chatListRequestSent => 'solicitud enviada';

  @override
  String get chatListBlocked => 'bloqueado';

  @override
  String get agoJustNow => 'ahora mismo';

  @override
  String agoMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'hace $count minutos',
      one: 'hace 1 minuto',
    );
    return '$_temp0';
  }

  @override
  String agoHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'hace $count horas',
      one: 'hace 1 hora',
    );
    return '$_temp0';
  }

  @override
  String agoDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'hace $count días',
      one: 'hace 1 día',
    );
    return '$_temp0';
  }

  @override
  String agoMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'hace $count meses',
      one: 'hace 1 mes',
    );
    return '$_temp0';
  }

  @override
  String agoYears(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'hace $count años',
      one: 'hace 1 año',
    );
    return '$_temp0';
  }

  @override
  String folderSyncLastPass(String when) {
    return 'Sincronizado $when';
  }

  @override
  String get inviteAcceptsHint => 'Un enlace de invitación o @nombre';

  @override
  String get chatTranslate => 'Traducir';

  @override
  String get chatTranslating => 'Traduciendo…';

  @override
  String get chatTranslateFailed => 'No se pudo traducir: toca para reintentar';

  @override
  String get chatTranslationShowOriginal => 'Mostrar el original';

  @override
  String get chatTranslateInto => 'Traducir a…';

  @override
  String get modelProvenanceTitleMismatch =>
      'Este modelo no coincide con el publicado';

  @override
  String get modelProvenanceTitleUnknown => 'Este modelo no se puede comprobar';

  @override
  String modelProvenanceBodyMismatch(String files) {
    return 'El hash de $files difiere del incluido en esta aplicación. O la copia de tu contacto no es el modelo publicado, o fue alterada. Un modelo es la entrada del motor que lee tu micrófono y tus mensajes.';
  }

  @override
  String get modelProvenanceBodyUnknown =>
      'Esta compilación no tiene un hash de referencia para este modelo, así que no hay con qué compararlo. No es una acusación: significa que aquí no se puede hacer la comprobación.';

  @override
  String get modelProvenanceInstallAnyway => 'Instalar de todos modos';

  @override
  String get modelProvenanceLoadManually => 'Buscarlo y cargarlo yo mismo';

  @override
  String get modelProvenanceRisk => 'Bajo tu propia responsabilidad.';

  @override
  String get modelSharingTitle => 'Responder a los contactos que piden modelos';

  @override
  String get modelSharingOn =>
      'Tus contactos ven qué modelos de idioma y de voz tienes, y pueden pedir una copia.';

  @override
  String get modelSharingOff =>
      'Tus contactos no reciben respuesta. No pueden distinguirlo de que no tengas modelos.';

  @override
  String get askContactsTitle => '¿Qué contactos tienen modelos?';

  @override
  String get askContactsWaiting =>
      'Aquí aparecen las listas de modelos de los contactos que respondan. Para obtener un archivo, abre su chat y pídeles que lo envíen. La falta de respuesta no significa que no tengan modelos.';

  @override
  String get askContactsAction => 'Buscar contactos con modelos';

  @override
  String get askContactsExplanation =>
      'Pregunta a los contactos aceptados qué modelos de traducción y voz tienen. Los archivos no se transfieren automáticamente.';

  @override
  String get modelProvenanceAskAnother => 'Preguntar a otro contacto';

  @override
  String settingsApiTokenCopiedClears(int seconds) {
    return 'Token copiado. El portapapeles se borrará en $seconds segundos.';
  }

  @override
  String get seedsChoiceTitle => 'Cómo este dispositivo encuentra la red';

  @override
  String get seedsChoiceBody =>
      'xVeil no tiene servidor central ni lista de nodos de entrada, así que un dispositivo nuevo necesita un nodo accesible. Elige si esta identidad puede buscarlo.';

  @override
  String get seedsUseBody =>
      'La aplicación encuentra la entrada sola, sin configurar nada. Consulta un índice público que nadie opera y quien reciba la consulta conocerá la dirección de este dispositivo. No quién eres.';

  @override
  String get seedsDeclineBody =>
      'Para esta identidad la aplicación no busca nada ni pregunta a nadie, así que ningún desconocido sabrá que existe. Tus otras identidades no se ven afectadas. Nada funciona hasta que añadas un nodo: no se pueden enviar mensajes ni llegará ninguno.';

  @override
  String get seedsChoiceChangeLater =>
      'Puedes cambiarlo más adelante en los ajustes de red.';

  @override
  String get seedsReofferTitle => 'Esta identidad no puede llegar a la red';

  @override
  String get seedsReofferBody =>
      'Elegiste usar solo los nodos que añadas tú, y no has añadido ninguno. Hasta que lo hagas no se puede enviar ni recibir ningún mensaje. Puedes añadir tu nodo ahora o dejar que la aplicación busque uno: consulta un índice público que nadie opera, y quien reciba la consulta conocerá la dirección desde la que se conecta este dispositivo. Lo que elijas vale solo para esta identidad.';

  @override
  String get seedsReofferUse => 'Buscar nodos';

  @override
  String get seedsReofferKeep => 'Mantener mi elección';

  @override
  String get seedsReofferDontAsk => 'No volver a mostrar';

  @override
  String get seedsNoNodeTitle => 'Todavía no hay forma de llegar a la red';

  @override
  String get seedsNoNodeBody =>
      'Esta identidad no busca nodos, así que necesita uno tuyo. Añádelo y la aplicación se conectará.';

  @override
  String get seedsNoNodeAction => 'Añadir mi nodo';

  @override
  String get seedsRestartToApply =>
      'La elección se guardó para esta identidad, pero no se pudo reiniciar el nodo en ejecución. Cierra la aplicación y ábrela de nuevo para conectarte.';

  @override
  String get seedsSaveFailed =>
      'No se pudo guardar esa elección. Solo se aplica a esta sesión.';

  @override
  String get dhtServeTitle => 'Ayudar a otros nodos';

  @override
  String get dhtServeOnSub =>
      'El dispositivo guarda parte de los registros de la red y ayuda a otros nodos a encontrarlos. Esto aumenta el tráfico en segundo plano.';

  @override
  String get dhtServeOffSub =>
      'Se pide a otros nodos que no usen este dispositivo para guardar o buscar registros. Menos nodos comparten la carga. Tus chats siguen funcionando.';

  @override
  String get dhtServeSaveFailed => 'No se pudo guardar el ajuste';

  @override
  String get seedsSwitchTitle => 'Buscar nodos disponibles';

  @override
  String get seedsSwitchOnSub =>
      'Activado para esta identidad: la aplicación encuentra la red por sí sola consultando un índice público que nadie opera. Quien reciba la consulta conocerá la dirección desde la que se conecta este dispositivo.';

  @override
  String get seedsSwitchOffSub =>
      'Desactivado para esta identidad: solo los nodos que añadas tú. No se conecta nada hasta que añadas uno. Tus otras identidades no se ven afectadas.';

  @override
  String get seedsSwitchSaveFailed =>
      'No se pudo guardar el cambio, así que no se ha aplicado.';

  @override
  String get devicesPullHistory => 'Traer datos de este dispositivo';

  @override
  String get devicesPullHistoryHint =>
      'La vinculación solo sincroniza desde ahora. Esto rellena lo anterior.';

  @override
  String get devicesPullTitle => 'Qué traer';

  @override
  String get devicesPullDepth => 'Cuánto de cada conversación';

  @override
  String get devicesPullDepthAll => 'Todo';

  @override
  String devicesPullDepthLast(int count) {
    return 'Últimos $count mensajes';
  }

  @override
  String get devicesPullAlso => 'Traer también';

  @override
  String get devicesPullCalls => 'Registro de llamadas';

  @override
  String get devicesPullReads => 'Lo que ya se leyó';

  @override
  String get devicesPullFiles => 'Archivos y fotos';

  @override
  String get devicesPullFilesHint =>
      'Pesado. Sin esto los mensajes llegan igual, solo que sin adjuntos.';

  @override
  String get devicesPullContactsAlways =>
      'Los contactos y sus estados vienen siempre — sin ellos este dispositivo rechaza el siguiente mensaje de cada uno.';

  @override
  String get devicesPullConfirm => 'Pedir';

  @override
  String devicesPullAsked(String device) {
    return 'Se pidió a $device. Lo que envíe aparecerá a medida que llegue — ambos dispositivos deben estar en línea.';
  }

  @override
  String get devicesPullNotSent =>
      'No se pudo publicar la solicitud en el grupo de dispositivos.';

  @override
  String get devicesResendSetup => 'Enviar de nuevo la configuración cifrada';

  @override
  String get devicesResendHint =>
      'Para un dispositivo ya vinculado que nunca la recibió';

  @override
  String get devicesSendUnreachable =>
      'El otro dispositivo no respondió. Abre xVeil allí, espera a que se conecte e inténtalo de nuevo.';

  @override
  String get devicesSendNoTargets =>
      'Todavía no hay ningún dispositivo vinculado al que enviar';

  @override
  String get networkBackgroundSetupFailed =>
      'No se pudo completar la configuración del funcionamiento en segundo plano. Revísala en los ajustes de red.';

  @override
  String get networkBackgroundOfferBody =>
      'Permite la actividad en segundo plano para recibir mensajes con la ventana de xVeil cerrada. La sesión sigue en memoria y xVeil comprueba el acceso al volver a abrir la aplicación. Android muestra una notificación permanente y puede aumentar el consumo de batería. En algunos teléfonos también debes quitar las restricciones de batería o activar el inicio automático.\n\nPuedes cambiar esta opción en Ajustes → Red overlay → Funcionar en segundo plano.';

  @override
  String get networkBackgroundNeverAsk => 'No volver a preguntar';

  @override
  String get settingsStorageHardening =>
      'Un paso de enmascaramiento no se completó';

  @override
  String settingsStorageHardeningBody(String detail) {
    return 'Una escritura quedó sin su disfraz habitual: $detail. Los datos están intactos; lo que está en duda es lo que una instantánea de este archivo podría revelar sobre esa escritura. Las siguientes no se ven afectadas.';
  }

  @override
  String get settingsStorageHardeningDismiss => 'Entendido';

  @override
  String get hardeningSyncNoticeTitle =>
      'Las escrituras de enmascaramiento quizá no estén en disco';

  @override
  String get hardeningSyncNoticeBody =>
      'Tus datos están guardados. Las escrituras adicionales que ocultan QUÉ cambió aún no habían llegado al disco. Si el dispositivo pierde energía antes, una instantánea posterior mostrará más de lo debido.';

  @override
  String get meetingPointsTitle => 'Dónde busca esta identidad';

  @override
  String get meetingPointDhtBitTorrent => 'El índice público de BitTorrent';

  @override
  String get mainlineSeedsTitle => 'Direcciones de Mainline DHT';

  @override
  String get mainlineSeedsSummary =>
      'Opcional. Útil al iniciar sin contactos guardados ni servidores de arranque disponibles.';

  @override
  String get mainlineSeedsHelp =>
      'Pide a un operador de red o a alguien que use Mainline la IP pública y el puerto UDP de un nodo DHT. Hasta tres direcciones, una por línea. Los nodos verán tu IP. Deja el campo vacío para la búsqueda automática.';

  @override
  String get mainlineSeedsInvalid =>
      'Introduce hasta tres IP públicas distintas con puertos del 1 al 65535. Pon las IPv6 entre corchetes.';

  @override
  String get meetingPointDhtBitTorrentSub =>
      'Millones de nodos que nadie opera. Quienes reciban la consulta conocerán la dirección desde la que se conecta este dispositivo.';

  @override
  String get meetingPointLocalNetwork => 'Esta red local';

  @override
  String get meetingPointLocalNetworkSub =>
      'Solo el cable de este edificio; no sale del segmento. Las máquinas que hay en él verán que esta busca.';

  @override
  String get meetingPointNostr => 'Relés públicos de Nostr';

  @override
  String get meetingPointNostrSub =>
      'Servidores web normales en el puerto 443, así que funciona donde los otros dos están bloqueados. Los relés a los que preguntas conocen la dirección desde la que se conecta este dispositivo.';

  @override
  String get meetingPointsAlwaysTitle => 'Seguir buscando ya conectado';

  @override
  String get meetingPointsAlwaysSub =>
      'Desactivado: esta identidad pregunta solo mientras no tiene ningún par. Activado: pregunta siempre, lo que ayuda a otros a encontrar la red y te cuesta la propia consulta.';

  @override
  String get meetingPointsSaveFailed =>
      'El cambio no se pudo guardar, así que no se aplicó.';

  @override
  String get meetingPointsNoneChosen =>
      'No has elegido ningún sitio: esta identidad no encontrará nada por sí sola.';

  @override
  String get transferTitle => 'Transferir datos';

  @override
  String get transferIntro =>
      'Guarda todo lo que tiene esta identidad en un archivo y léelo en otro dispositivo. La importación fusiona: lo que falta se añade, lo que ya está se conserva y de dos versiones gana la más reciente.';

  @override
  String get transferExportTitle => 'Exportar';

  @override
  String transferContents(int contacts, int messages, int calls) {
    return '$contacts conversaciones, $messages mensajes, $calls llamadas';
  }

  @override
  String transferContentsGroups(int groups, int cloud) {
    return 'Grupos y Espacios: $groups, entradas de la nube: $cloud';
  }

  @override
  String get transferContentsGroupsNote =>
      'Los grupos viajan enteros: miembros, historial y las claves para leerlo. La lista de dispositivos no: un dispositivo restaurado se une como se une cualquiera.';

  @override
  String get transferIncludeFiles => 'Incluir archivos';

  @override
  String transferSizes(String without, String with_, int files) {
    return 'Sin archivos unos $without MB; con archivos unos $with_ MB ($files archivos)';
  }

  @override
  String transferOversizeFiles(int count) {
    return '$count archivo(s) superan los 64 MB y solo constarán por su nombre.';
  }

  @override
  String get transferIncludeIdentity => 'Incluir la identidad';

  @override
  String get transferIncludeIdentityHint =>
      'Una instalación limpia se convierte en este dispositivo desde un solo archivo. La clave de identidad viaja cerrada: restaurarla necesita el secreto que la abre.';

  @override
  String get transferIdentityNeedsCode =>
      'Para restaurar la identidad desde este archivo necesitarás TU CÓDIGO DE RECUPERACIÓN, el que guardaste junto al certificado. No está en el fichero y no es la contraseña del archivo. Sin él, este archivo restaura las conversaciones y una identidad distinta.';

  @override
  String get transferIdentityNeedsPhrase =>
      'Para restaurar la identidad desde este archivo necesitarás TUS 24 PALABRAS. No están en el fichero y no son la contraseña del archivo. Sin ellas, este archivo restaura las conversaciones y una identidad distinta.';

  @override
  String get transferIdentityWarning =>
      'Este archivo SERÁ tu identidad. Quien lo obtenga, será tú. Guárdalo como las 24 palabras y prefiere la exportación con contraseña.';

  @override
  String get transferExportOpen => 'Guardar abierto';

  @override
  String get transferExportSealed => 'Guardar con contraseña';

  @override
  String get transferExportPasswordTitle => 'Contraseña del archivo';

  @override
  String get transferPasswordLabel => 'Contraseña';

  @override
  String get transferWorking => 'Trabajando…';

  @override
  String get transferExportFailed =>
      'No se pudo guardar el archivo. Comprueba el destino e inténtalo de nuevo.';

  @override
  String get transferExportIdentityUnavailable =>
      'Las claves necesarias para restaurar esta identidad no están disponibles. Desactiva «Incluir la identidad» para guardar las conversaciones y los archivos.';

  @override
  String get transferIdentitySwitched =>
      'Cambiaste de identidad, así que no se realizó: pertenece a la identidad desde la que se inició.';

  @override
  String transferProgress(int done, int total) {
    return '$done de $total';
  }

  @override
  String transferExportDone(int records, int files, String mb) {
    return 'Escrito: $records registros, $files archivos, $mb MB.';
  }

  @override
  String transferExportFilesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Falta el contenido de $count archivos en la copia.',
      one: 'Falta el contenido de 1 archivo en la copia.',
    );
    return '$_temp0';
  }

  @override
  String get transferImportTitle => 'Importar';

  @override
  String get transferImportBody =>
      'Elige un archivo escrito por esta misma identidad en otro dispositivo. No se aplica nada hasta que confirmes su contenido.';

  @override
  String get transferImportPick => 'Elegir archivo';

  @override
  String get transferImportPasswordTitle => 'El archivo está protegido';

  @override
  String get transferImportConfirmTitle => '¿Fusionar este archivo?';

  @override
  String transferImportConfirmBody(
    String id,
    String when,
    int messages,
    int files,
  ) {
    return 'Identidad $id…, escrito el $when. Contiene $messages mensajes y $files archivos. Lo existente se conserva; solo se añade lo que falta.';
  }

  @override
  String get transferImportAction => 'Fusionar';

  @override
  String transferImportDone(int events, int files, int settings) {
    return 'Fusionado: $events entradas, $files archivos restaurados, $settings ajustes completados.';
  }

  @override
  String transferImportPartial(
    int events,
    int files,
    int settings,
    int failed,
  ) {
    return 'Fusionado: $events entradas, $files archivos añadidos, $settings ajustes completados, pero $failed no se pudieron escribir. Inténtalo de nuevo; lo que sí se guardó se conserva.';
  }

  @override
  String transferImportInterrupted(
    String reason,
    int events,
    int files,
    int settings,
  ) {
    return 'Se interrumpió la importación. $reason Entradas enviadas para combinar: $events. Archivos guardados: $files. Ajustes guardados: $settings.';
  }

  @override
  String get transferRefusedOtherIdentity =>
      'Este archivo pertenece a otra identidad. Fusionarlo te atribuiría mensajes ajenos.';

  @override
  String get transferImportProfileSaved => 'Se guardaron los datos del perfil.';

  @override
  String get transferRefusedHasIdentity =>
      'El archivo trae una identidad y este dispositivo ya tiene una. Impórtalo en una instalación nueva.';

  @override
  String get transferRefusedNotReady =>
      'La app aún no está lista para fusionar: abre cualquier chat e inténtalo de nuevo.';

  @override
  String get transferBadPassword =>
      'Contraseña incorrecta o el archivo fue modificado.';

  @override
  String get transferTruncated =>
      'El archivo está incompleto: la copia no terminó.';

  @override
  String get transferNotAnArchive => 'Ese archivo no es un archivo de xVeil.';

  @override
  String get transferUnsupportedVersion =>
      'Este archivo de xVeil usa una versión de formato no compatible.';

  @override
  String get transferCorrupt => 'El archivo está dañado.';

  @override
  String get settingsTransferHint =>
      'Mover todo a otro dispositivo mediante un archivo';

  @override
  String get transferTooLarge =>
      'El archivo describe un registro mucho mayor de lo que xVeil escribe, así que no se leyó.';

  @override
  String get cloudFolderShareRevokeFailed =>
      'No se pudo revocar el enlace: puede seguir funcionando. Inténtalo de nuevo.';

  @override
  String get callVideoPausedForAudioTitle =>
      'Vídeo pausado para proteger el audio';

  @override
  String get callVideoPausedForAudioBody =>
      'La transmisión de vídeo se reanudará automáticamente cuando el audio sea estable. La cámara o la pantalla compartida sigue activa.';

  @override
  String get callWeakLinkTitle => 'Conexión débil';

  @override
  String get callWeakLinkBodyLocal =>
      'Tu vídeo no está llegando. Desactivarlo debería estabilizar el audio.';

  @override
  String get callWeakLinkBodyPeer =>
      'La conexión de tu contacto no soporta vídeo. Desactivar el tuyo debería estabilizar el audio.';

  @override
  String get callWeakLinkTurnOffVideo => 'Desactivar vídeo';

  @override
  String get callWeakLinkAskPeer => 'Pedírselo también';

  @override
  String get callWeakLinkDismiss => 'Mantener vídeo';

  @override
  String get callWeakLinkAsked => 'Se pidió a tu contacto enviar solo audio';

  @override
  String get clearRequestsTitle => 'Solicitudes de borrado';

  @override
  String get clearRequestsHint =>
      'Los chats configurados para preguntarte antes de borrar recogen aquí sus solicitudes. Todavía no se ha borrado nada y a la otra persona no se le informa de ninguna manera.';

  @override
  String get clearRequestsEmpty => 'Nadie ha pedido borrar un chat';

  @override
  String clearRequestsFrom(String who) {
    return '$who pide borrar vuestro chat';
  }

  @override
  String get clearRequestsBody =>
      'Borrar elimina todos los mensajes de ese chat de este dispositivo y de tus otros dispositivos. No se puede deshacer.';

  @override
  String get clearRequestsKeep => 'Conservar';

  @override
  String get clearRequestsErase => 'Borrar';

  @override
  String get clearRequestsConfirmTitle => '¿Borrar los mensajes de este chat?';

  @override
  String get clearRequestsConfirmBody =>
      'Todos los mensajes de ese chat se borran aquí y en tus otros dispositivos. No se puede deshacer.';

  @override
  String get chatMenuClearPolicy =>
      'Quién puede borrar este chat en mi dispositivo';

  @override
  String get clearPolicyAnyone => 'Cualquiera del chat';

  @override
  String get clearPolicyAdmins => 'Solo un administrador';

  @override
  String get clearPolicyAsk => 'Preguntarme cada vez';

  @override
  String get clearPolicyNever => 'Nadie';

  @override
  String get clearPolicyHint =>
      'Borrar el historial es una solicitud, y esto es tu respuesta. Tu propio borrado se aplica aquí y en tus otros dispositivos siempre, elijas lo que elijas. Un chat 1:1 no tiene administradores, así que \"solo un administrador\" rechaza.';

  @override
  String get clearRequestsNotificationTitle => 'Alguien pide borrar un chat';

  @override
  String clearRequestsNotificationBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count chats esperan tu respuesta. No se ha borrado nada.',
      one: 'Un chat espera tu respuesta. No se ha borrado nada.',
    );
    return '$_temp0';
  }

  @override
  String get groupRemoveMine => 'Quitar mis mensajes';

  @override
  String get groupRemoveMineConfirmTitle =>
      '¿Quitar tus mensajes de este dispositivo?';

  @override
  String get groupRemoveMineConfirmBody =>
      'Todos los mensajes que escribiste en este grupo se borran de este dispositivo. Los demás miembros conservan sus copias salvo que decidan lo contrario. No se puede deshacer.';

  @override
  String get groupRemoveMineConfirm => 'Quitar';

  @override
  String get groupRemoveMineAskTitle =>
      '¿Pedir a los demás que también los borren?';

  @override
  String get groupRemoveMineAskBody =>
      'La app de cada miembro responde según el ajuste de su dueño: puede borrar al instante, preguntarle o negarse. No se te dice cuál.';

  @override
  String get groupRemoveMineAskNo => 'No pedir';

  @override
  String get groupRemoveMineAskYes => 'Pedir';

  @override
  String get groupEraseShared => 'Borrar mensajes para todos';

  @override
  String get groupEraseSharedConfirmTitle =>
      '¿Borrar los mensajes de este grupo?';

  @override
  String get groupEraseSharedConfirmBody =>
      'Todos los mensajes de este grupo se borran de este dispositivo y se pide a cada miembro que borre lo mismo. La app de cada uno responde según el ajuste de su dueño, y no se te dice cuál. No se puede deshacer.';

  @override
  String get groupEraseSharedConfirm => 'Borrar';

  @override
  String get groupClearPolicy =>
      'Quién puede borrar los mensajes de este grupo en mi dispositivo';

  @override
  String get groupClearPolicyHint =>
      'Borrar es una petición, y aquí está tu respuesta. Lo que borras tú se borra aquí elijas lo que elijas. «Solo administradores» son el dueño del grupo y sus administradores.';

  @override
  String clearRequestsGroupOwn(String who) {
    return '$who pide borrar sus propios mensajes en un grupo';
  }

  @override
  String clearRequestsGroupAll(String who) {
    return '$who pide borrar los mensajes de un grupo';
  }

  @override
  String get clearRequestsGroupBody =>
      'Borrar quita esos mensajes de este dispositivo. No se puede deshacer.';

  @override
  String get clearRequestsGroupOwnConfirmTitle =>
      '¿Borrar los mensajes de este miembro en el grupo?';

  @override
  String get clearRequestsGroupAllConfirmTitle =>
      '¿Borrar los mensajes de este grupo?';

  @override
  String get quickUnlockTitle => 'Desbloqueo rápido';

  @override
  String get hideOnFocusLoss => 'Ocultar contenido al perder el foco';

  @override
  String get hideOnFocusLossHint =>
      'Si se desactiva, el contenido puede verse al cambiar de aplicación. El bloqueo con contraseña se configura por separado.';

  @override
  String get hideOnFocusLossError =>
      'No se pudo guardar la preferencia de privacidad de la ventana.';

  @override
  String get macCaptureLimit =>
      'En macOS, el contenido protegido puede aparecer en grabaciones de toda la pantalla.';

  @override
  String get protectedScreenCaptureTitle =>
      'Bloquear capturas y grabaciones de pantallas protegidas';

  @override
  String get protectedScreenCaptureWarning =>
      'Se aplica a todo el perfil de la aplicación. Los códigos de recuperación, las contraseñas mientras las escribes y otros datos sensibles podrían aparecer al capturar, grabar o compartir la pantalla.';

  @override
  String get protectedScreenCaptureAllow => 'Permitir capturas';

  @override
  String get protectedScreenCaptureSaveFailed =>
      'No se pudo guardar el ajuste de captura de pantalla. Inténtalo de nuevo.';

  @override
  String get quickUnlockMenuHint => 'Patrón y autenticación del dispositivo';

  @override
  String get quickUnlockHint =>
      'Elige métodos para desbloquear la pantalla. Para abrir también el contenedor tras reiniciar, activa la opción siguiente. La contraseña sigue disponible. Ajustes locales.';

  @override
  String get quickUnlockPattern => 'Patrón';

  @override
  String get quickUnlockDraw =>
      'Selecciona al menos 4 puntos distintos, en orden. Dibuja o pulsa. Deja ambas cuadrículas vacías para conservar el patrón.';

  @override
  String get quickUnlockRepeat => 'Repite la secuencia';

  @override
  String get quickUnlockReset => 'Borrar ambas cuadrículas';

  @override
  String get quickUnlockMismatch => 'Las secuencias no coinciden.';

  @override
  String get quickUnlockSystem => 'Autenticación del dispositivo';

  @override
  String get quickUnlockSystemHint =>
      'Huella o reconocimiento facial del sistema. Windows Hello también puede ofrecer el PIN. xVeil no almacena datos biométricos.';

  @override
  String get quickUnlockUnavailable =>
      'La autenticación no está disponible o no hay biometría registrada.';

  @override
  String get quickUnlockReason => 'Desbloquear la pantalla de xVeil';

  @override
  String get quickUnlockSaveFailed =>
      'No se pudo guardar. Comprueba la contraseña, los patrones (al menos 4 puntos) y la autenticación; espera si hay un límite de intentos.';

  @override
  String get quickUnlockWithPattern => 'Desbloquear con patrón';

  @override
  String get nicknameUsageHint =>
      'Comparte @nombre: se puede introducir en Añadir contacto. El nombre pertenece a tu identidad; el ID del nodo no cambia.';

  @override
  String get avatarChoose => 'Elegir foto';

  @override
  String get avatarRemove => 'Eliminar foto';

  @override
  String get avatarSharingHint =>
      'Tu foto se comparte con contactos aceptados y dispositivos vinculados, sin nombre de archivo ni metadatos originales.';

  @override
  String get avatarFailed =>
      'No se pudo guardar la foto. Elige una imagen de hasta 8 MiB e inténtalo de nuevo.';

  @override
  String get startupUnlockTitle => 'Desbloquear también tras reiniciar';

  @override
  String get startupUnlockBiometricOnlyHint =>
      'Sin volver a introducir el patrón, el acceso tras reiniciar usará solo la biometría. Se conservará el patrón de bloqueo de pantalla.';

  @override
  String get startupUnlockHint =>
      'Guarda este acceso en el almacén seguro del sistema de este dispositivo. La entrada revela que hay un acceso rápido configurado, incluso con el contenedor oculto bloqueado. Sustituye el acceso anterior del perfil. Conserva la contraseña: restablecer el sistema o cambiar la biometría puede impedir el acceso rápido.';

  @override
  String get startupUnlockFailed =>
      'No se pudo desbloquear. Comprueba el patrón o la confirmación del sistema; espera tras varios fallos. Puedes introducir la contraseña del contenedor.';

  @override
  String get startupUnlockBiometricFailed =>
      'El acceso biométrico requiere un método de acceso guardado. Introduce tu contraseña y comprueba la opción de acceso tras reiniciar y la biometría en los ajustes de desbloqueo rápido.';

  @override
  String get wipeLeftQuickUnlock =>
      'acceso rápido guardado en el sistema (no se pudo verificar su eliminación)';

  @override
  String get startupUnlockConsentSaveFailed =>
      'Se guardaron los ajustes de bloqueo. xVeil no pudo guardar la autorización para iniciar sesión después de reiniciar.';

  @override
  String get startupUnlockConsentRemoveFailed =>
      'Se guardaron los ajustes de bloqueo y se eliminó la entrada del sistema. xVeil no pudo guardar el cambio en el ajuste de inicio de sesión.';

  @override
  String get startupUnlockSaveFailed =>
      'Se guardaron los ajustes de bloqueo. No se pudo configurar el inicio de sesión tras reiniciar en el almacén del sistema. Desbloquea el dispositivo y vuelve a guardar. La contraseña del contenedor sigue funcionando.';

  @override
  String get startupUnlockDisableFailed =>
      'Se guardaron los ajustes de bloqueo de pantalla. No se pudo confirmar que se haya eliminado del almacenamiento del sistema el acceso rápido tras reiniciar.';

  @override
  String get startupUnlockReview =>
      'No se pudo confirmar el acceso rápido tras reiniciar. Para configurarlo de nuevo, elige un método de acceso, introduce tu contraseña y guarda los cambios. Para desactivarlo, apaga esta opción y guarda los cambios.';

  @override
  String get chatFileSavePermissionDenied =>
      'No hay permiso para escribir aquí. Elige otra carpeta o permite el acceso en el selector de archivos del sistema.';

  @override
  String get chatFileSavedToChosenFolder =>
      'Archivo guardado en la ubicación elegida';

  @override
  String get chatFileDownloadedInApp =>
      'Descargado en la carpeta de la aplicación. Usa «Guardar como» para elegir una carpeta en Archivos.';

  @override
  String get chatFileSaveAs => 'Guardar como';

  @override
  String get callLockScreenTitle => 'Llamadas en la pantalla de bloqueo';

  @override
  String get callLockScreenAllowed =>
      'Se permiten llamadas a pantalla completa. Mantén activo el nodo en segundo plano para recibir llamadas con la aplicación cerrada.';

  @override
  String get callLockScreenPermissionHint =>
      'Las llamadas a pantalla completa están desactivadas en los ajustes de Android.';

  @override
  String get callLockScreenPermissionUnknown =>
      'xVeil no pudo comprobar el permiso para llamadas a pantalla completa.';

  @override
  String get callLockScreenSettingsFailed =>
      'No se pudieron abrir los ajustes de notificaciones de llamadas de Android.';

  @override
  String get callAlertSettingsTitle => 'Notificaciones de llamadas entrantes';

  @override
  String get callAlertSettingsEnabled =>
      'Android permite las notificaciones de llamadas entrantes.';

  @override
  String get callAlertSettingsAppBlocked =>
      'Las notificaciones de xVeil están desactivadas en los ajustes de Android.';

  @override
  String get callAlertSettingsChannelBlocked =>
      'El canal de notificaciones de llamadas entrantes está desactivado en Android.';

  @override
  String get callAlertSettingsChannelReduced =>
      'La importancia de las notificaciones de llamadas es menor en Android. Las llamadas a pantalla completa necesitan una importancia alta.';

  @override
  String get callAlertSettingsUnknown =>
      'xVeil no pudo comprobar las notificaciones de llamadas entrantes en los ajustes de Android.';

  @override
  String get inviteShareTab => 'Compartir';

  @override
  String get inviteAddTab => 'Añadir';

  @override
  String get inviteShowLink => 'Mostrar enlace de contacto';

  @override
  String get inviteNotReady =>
      'Tu QR aparecerá cuando el nodo esté listo. Puedes añadir un contacto en la pestaña Añadir.';

  @override
  String get callNoiseSuppression => 'Supresión de ruido del micrófono';

  @override
  String get callNoiseSuppressionHint =>
      'Reduce el ruido de fondo del micrófono. La cancelación de eco sigue activada.';

  @override
  String get callNoiseSuppressionFailed =>
      'No se pudo cambiar la supresión de ruido.';

  @override
  String get onboardRecoveryCertificateDetails =>
      'Ver certificado de recuperación';

  @override
  String get onboardRecoveryCodeOnlyNow => 'Este código solo se muestra ahora.';

  @override
  String get quickUnlockMethods => 'Métodos de desbloqueo';

  @override
  String get startupUnlockBrief =>
      'Guarda una credencial de acceso en el SO. El acceso rápido será detectable.';

  @override
  String get storageHiddenBrief => 'Espacio oculto cifrado';

  @override
  String get storagePlainBrief =>
      'La presencia de datos es visible en este dispositivo';

  @override
  String get storageCompactBrief =>
      'Se necesitan las contraseñas de todas las identidades. Las demás se eliminarán.';

  @override
  String get storageAutoCompactBrief =>
      'Conserva solo la identidad actual. Actívalo solo si es la única aquí.';

  @override
  String get storagePaddingBrief =>
      'Usa menos espacio; oculta menos el tamaño. Se aplica al reabrir.';

  @override
  String get seedsSwitchOnBrief =>
      'Búsqueda activada. El directorio conoce tu dirección de red.';

  @override
  String get seedsSwitchOffBrief =>
      'Búsqueda desactivada. Añade un nodo manualmente.';

  @override
  String get onboardRecoveryWhy => 'Por qué guardar el certificado';

  @override
  String get nodeConnectTitle => 'Conectar por QR';

  @override
  String get nodeConnectHint =>
      'Ejecute veil-connect en el servidor y escanee el QR temporal. Mantenga la terminal abierta.';

  @override
  String get nodeConnectLink => 'Código temporal de conexión';

  @override
  String get nodeConnectTrust =>
      'Conecte solo su servidor. Este QR permite controlarlo con los permisos de la cuenta que ejecuta veil-connect. El acceso termina al cerrar el script.';

  @override
  String get nodeConnectAction => 'Conectar';

  @override
  String get nodeConnectTemporary => 'Acceso temporal por HTTPS';

  @override
  String get nodeConnectExpired =>
      'El acceso caducó. Ejecute veil-connect de nuevo y escanee el nuevo QR.';

  @override
  String get nodeConnectError =>
      'No se pudo conectar. Compruebe el código, la dirección, el puerto y el certificado.';

  @override
  String get nodeConnectRefresh => 'Renovar acceso por QR';

  @override
  String get folderSyncSavedTitle => 'Copias guardadas';

  @override
  String get folderSyncSavedHint =>
      'Guardar como crea un archivo separado. Una copia entrante puede estar incompleta si se interrumpió la transferencia.';

  @override
  String get folderSyncSavedPrevious => 'Versión anterior';

  @override
  String get folderSyncSavedIncoming => 'Copia entrante';

  @override
  String get folderSyncSavedUnknown => 'Copia sin nombre registrado';

  @override
  String get folderSyncSavedUnreadable => 'No se puede leer esta copia';

  @override
  String get folderSyncSavedEmpty => 'Aún no hay copias guardadas.';

  @override
  String get folderSyncSavedLoadFailed =>
      'No se pudieron leer las copias. La carpeta puede estar ocupada; actualice la lista.';

  @override
  String get folderSyncSavedChanged =>
      'La copia cambió durante la lectura. Actualice la lista e intente guardarla de nuevo.';

  @override
  String get folderSyncSavedSessionChanged =>
      'La identidad cambió o se bloqueó. Abra esta lista de nuevo.';

  @override
  String get folderSyncSavedRefresh => 'Actualizar lista';

  @override
  String get folderSyncSavedNext => 'Página siguiente';

  @override
  String get folderSyncSavedRemove => 'Eliminar copia guardada';

  @override
  String get folderSyncSavedRemoveConfirm =>
      'La copia seleccionada se eliminará definitivamente. Guárdala en otro lugar si la necesitas. Se conserva el archivo sincronizado actual. Las copias necesarias para la recuperación no se pueden eliminar.';

  @override
  String get folderSyncSavedRemoved => 'Copia guardada eliminada';

  @override
  String get folderSyncSavedRemoveFailed =>
      'No se pudo eliminar esta copia. Puede ser necesaria para la recuperación. Actualiza la lista o guárdala en otro lugar.';

  @override
  String get storageEncryptedTitle => 'Almacenamiento cifrado';

  @override
  String get storageEncryptedBrief =>
      'Un almacén cifrado independiente por identidad.';

  @override
  String get storageEncryptedBody =>
      'El número de identidades es visible. Se libera espacio de esta identidad sin tocar los espacios ocultos.';

  @override
  String get storageChooseIdentity => 'Elige una identidad';

  @override
  String get storageSelectionFailed =>
      'No se pudo cambiar el almacenamiento. Inténtalo de nuevo.';

  @override
  String get storageOpenPlain => 'Abrir sin contraseña';

  @override
  String get storageOwnedCleanup =>
      'El espacio de esta identidad se libera automáticamente.';

  @override
  String get storageUnencryptedTitle => 'Almacenamiento sin cifrar';

  @override
  String get storageUnencryptedBrief =>
      'Los datos del dispositivo no están protegidos con contraseña.';

  @override
  String get storageUnencryptedWarning =>
      'Quien pueda leer los archivos de la aplicación podrá leer mensajes, archivos y claves de identidad. Úsalo solo en un dispositivo de confianza.';

  @override
  String get storagePlainMasterWarning =>
      'Este maestro sin cifrar guardará sin cifrar las claves de todas las identidades vinculadas.';

  @override
  String get storageNewIdentityMode => 'Almacenamiento de la nueva identidad';

  @override
  String get storageNewMasterMode => 'Almacenamiento del espacio';

  @override
  String get identityEraseRecoveryTitle =>
      'La eliminación de la identidad no ha terminado';

  @override
  String get identityEraseRecoveryBody =>
      'Reintenta para terminar la operación. Las identidades permanecerán desconectadas hasta entonces.';

  @override
  String get identityEraseRecoveryHint =>
      'Si vuelve a fallar, guarda un informe de errores.';

  @override
  String get identityEraseRecoveryLock => 'Bloquear';

  @override
  String get identityEraseRecoveryFailed =>
      'No se pudo terminar la eliminación. Puedes volver a intentarlo.';

  @override
  String get identityEraseReview => 'Revisar otros archivos';

  @override
  String get identityEraseReviewTitle =>
      'Otros archivos en la carpeta de esta identidad';

  @override
  String identityEraseReviewSummary(int files, int directories, int bytes) {
    return 'Archivos: $files. Carpetas: $directories. Tamaño: $bytes bytes.';
  }

  @override
  String get identityEraseReviewWarning =>
      'xVeil no reconoce estos archivos. ¿Eliminarlos junto con esta identidad? Esta acción no se puede deshacer. No se eliminarán otras identidades.';

  @override
  String get identityEraseReviewConfirm => 'Eliminar todo en esta identidad';

  @override
  String get decoyStorageTitle => 'Acceso y almacenamiento';

  @override
  String get decoyStorageHint =>
      'Para usar esta contraseña, elige Espacio oculto al iniciar sesión. Las identidades cifradas y sin cifrar siguen en el catálogo público. Una maestra sin cifrar expone las claves de todas las identidades vinculadas.';

  @override
  String get identitySetupRecoveryTitle => 'La creación no se completó';

  @override
  String get identitySetupRecoveryBlank =>
      'Este espacio todavía no tiene una identidad. Puedes crearla aquí siguiendo los pasos habituales para guardar el certificado de recuperación.';

  @override
  String get identitySetupRecoveryPending =>
      'La creación se detuvo tras guardar datos. xVeil no iniciará una identidad ni reemplazará esos registros. Guarda un informe y vuelve al acceso.';

  @override
  String get identitySetupRecoveryCreate =>
      'Crear una identidad en este espacio';

  @override
  String get identitySetupRecoveryMasterTitle =>
      '¿Estabas creando una maestra?';

  @override
  String get identitySetupRecoveryMasterBody =>
      'Si creabas una maestra de coacción, vuelve a la maestra original y repite la operación con la misma contraseña. No crees aquí una identidad normal en su lugar.';

  @override
  String get identitySetupReplayBody =>
      'Completa la creación de esta identidad con los datos guardados.';

  @override
  String get identitySetupReplayAction => 'Completar creación';

  @override
  String get identitySetupReplayError =>
      'No se pudo completar la creación. Revisa la contraseña; guarda un informe si el error se repite.';

  @override
  String get storageOwnedReclaim => 'Liberar espacio';

  @override
  String get storageOwnedReclaimHelp =>
      'Compacta el almacenamiento de esta identidad conservando sus mensajes, archivos y claves. Normalmente el espacio se libera automáticamente.';

  @override
  String get profileErasurePendingTitle =>
      'El borrado del almacenamiento no ha terminado';

  @override
  String get profileErasurePendingBody =>
      'Es posible que algunos datos ya se hayan eliminado. El inicio de sesión normal está bloqueado temporalmente para evitar reemplazar datos mientras el borrado está pendiente.';

  @override
  String get compactOfferVisibleHint =>
      'Estos almacenes separados conservan sus datos. Desbloquee cada uno para actualizar los enlaces a identidades ocultas.';

  @override
  String get compactOfferApprovePlaintext => 'Permitir actualizar enlaces';

  @override
  String get compactOfferOutcomeUncertain =>
      'El contenedor podría haber cambiado. No repita la compactación. Reinicie la aplicación y compruebe sus identidades.';

  @override
  String get masterSetupReplayBody =>
      'Completa la creación del maestro y su nueva identidad con el plan guardado. Se conservarán las identidades existentes.';

  @override
  String get masterSetupReplayPassword => 'Contraseña del maestro';

  @override
  String get masterSetupReplayChildPassword =>
      'Contraseña de la nueva identidad';

  @override
  String get masterAppendReplayBody =>
      'Continúa añadiendo la nueva identidad. Se conservarán los datos existentes.';

  @override
  String get storageAclPotentialGrants =>
      'La lista de control incluye estos permisos. Las reglas de denegación y la pertenencia a grupos pueden limitar el acceso efectivo.';

  @override
  String get storageAclSettingsReadOnly =>
      'xVeil puede leer estos ajustes. Podrá guardar cambios cuando el archivo pertenezca a tu cuenta y las demás cuentas carezcan de permiso de escritura.';

  @override
  String get storageAclUnlockReadRisk =>
      'Otras cuentas podrían leer este almacenamiento. Revisa las cuentas y los permisos antes de decidir si quieres continuar.';

  @override
  String get folderSyncConfirmRoot => 'Confirmar carpeta';

  @override
  String folderSyncConfirmExistingRoot(String path) {
    return 'Confirma que $path es la carpeta de este par. Se aplicarán el historial de sincronización y los ajustes de eliminación existentes.';
  }

  @override
  String folderSyncWindowsRootRedirectable(String path) {
    return 'Los permisos de Windows podrían permitir a otra cuenta redirigir $path. Elige una carpeta con una ruta protegida frente a redirecciones o pide a un administrador que revise sus permisos.';
  }

  @override
  String get mediaCameraPermissionDenied =>
      'Se denegó el acceso a la cámara. Permite que xVeil la use en los ajustes de privacidad del sistema y vuelve a intentarlo.';

  @override
  String get mediaMicrophonePermissionDenied =>
      'Se denegó el acceso al micrófono. Permite que xVeil lo use en los ajustes de privacidad del sistema y vuelve a intentarlo.';

  @override
  String get mediaPermissionCheckUnavailable =>
      'No se pudo comprobar el acceso al dispositivo. Abre los ajustes de privacidad del sistema o vuelve a intentarlo.';

  @override
  String get mediaScreenPermissionDeclined =>
      'Se rechazó el permiso para compartir la pantalla o se cerró la solicitud. Inicia la función de nuevo y confirma la solicitud del sistema.';

  @override
  String get mediaScreenStartFailed =>
      'No se pudo iniciar el uso compartido de pantalla. Cierra otras capturas de pantalla y vuelve a intentarlo.';

  @override
  String get mediaScreenStopUnconfirmed =>
      'No se pudo confirmar que se dejó de compartir la pantalla. Vuelve a intentarlo.';

  @override
  String get notificationPermissionDenied =>
      'Las notificaciones del sistema están desactivadas para xVeil. Puedes activarlas en los ajustes del sistema.';

  @override
  String get devicesPairLanDenied =>
      'El sistema denegó el acceso a la red local. Revisa los permisos de red local o el cortafuegos para xVeil, o usa el otro método de vinculación.';

  @override
  String get quickUnlockAuthCancelled =>
      'Se canceló la autenticación del sistema. Inténtalo de nuevo o usa tu contraseña.';

  @override
  String get quickUnlockAuthNotEnrolled =>
      'Configura la biometría o el inicio de sesión del dispositivo en los ajustes del sistema y vuelve a intentarlo.';

  @override
  String get quickUnlockAuthLockedOut =>
      'La autenticación del sistema está bloqueada. Usa tu contraseña y desbloquea la biometría en los ajustes del sistema.';

  @override
  String get quickUnlockAuthFailed =>
      'El sistema no pudo autenticarte. Revisa los ajustes de inicio de sesión del dispositivo o usa tu contraseña.';

  @override
  String get storageAclMaintenanceBlocked =>
      'Esta operación reemplaza un archivo cuyos permisos xVeil no puede conservar. Revisa sus permisos antes de volver a intentarlo.';

  @override
  String get storageAclRetryOperation =>
      'Elección guardada. Repite la operación cuando quieras.';

  @override
  String get storageAclReview => 'Revisar permisos de acceso';

  @override
  String get startupRuntimeAccessDenied =>
      'El sistema operativo denegó el acceso a la carpeta de control de conexiones. Revisa los permisos de tu cuenta o elige otra carpeta.';

  @override
  String get plainDownloadExistingDestination =>
      'Ya existe un archivo en ese lugar. Elige otro nombre para conservarlo.';

  @override
  String get exportAccessPolicyCannotBePreserved =>
      'No se pudieron conservar los permisos del archivo existente. El archivo se conservó. Elige otro nombre.';

  @override
  String get exportDestinationChanged =>
      'El destino cambió durante el guardado. Comprueba la carpeta y vuelve a elegir un nombre.';

  @override
  String get exportDestinationNotFile =>
      'La ruta seleccionada apunta a una carpeta u otro objeto. Elige un nombre de archivo normal.';

  @override
  String get exportPartialMayRemain =>
      'Es posible que quede un archivo incompleto en la ubicación seleccionada.';

  @override
  String get folderSyncPropagateDeletions => 'Sincronizar eliminaciones';

  @override
  String get folderSyncPropagateDeletionsHelp =>
      'Las eliminaciones se pausan mientras otras cuentas puedan modificar la carpeta.';

  @override
  String get folderSyncAclTraversalRisk =>
      'Otras cuentas pueden atravesar esta carpeta. Pueden acceder a elementos por su nombre si sus permisos lo permiten.';

  @override
  String get storageAclInheritedGrants =>
      'Permisos que pueden heredar los elementos de esta carpeta';

  @override
  String get startupUnlockVaultCancelled =>
      'Se canceló la autenticación del sistema. Vuelve a guardar para configurar el inicio de sesión tras reiniciar.';

  @override
  String get startupUnlockVaultNotEnrolled =>
      'El almacén requiere una biometría registrada. Configura una huella o el reconocimiento facial en los ajustes del sistema y vuelve a guardar.';

  @override
  String get startupUnlockVaultLockedOut =>
      'El sistema bloqueó temporalmente la autenticación biométrica. Desbloquea el dispositivo con su código y vuelve a guardar.';

  @override
  String get startupUnlockVaultProtectionChanged =>
      'El sistema invalidó la clave de inicio de sesión guardada. Revisa la configuración biométrica y vuelve a guardar con la contraseña del contenedor.';

  @override
  String get startupUnlockVaultUnavailable =>
      'El almacén del sistema o la autenticación biométrica no están disponibles. Revisa el dispositivo y los ajustes de seguridad antes de volver a guardar.';

  @override
  String get networkBackgroundRequestUnavailable =>
      'Android no pudo abrir la solicitud de exención de batería. Puedes revisar este permiso en los ajustes del sistema.';

  @override
  String get mediaPermissionRestricted =>
      'Una restricción del sistema bloquea el acceso al micrófono o a la cámara.';

  @override
  String get transferArchivePickFailed =>
      'No se pudo seleccionar un archivo. Intenta elegirlo de nuevo.';

  @override
  String transferArchiveReadFailed(String path, String reason) {
    return 'No se pudo leer el archivo en $path. $reason';
  }

  @override
  String get plainDownloadChooseDestinationAgain =>
      'La aplicación no pudo verificar el archivo original de la descarga. Vuelve a elegir dónde guardarlo.';

  @override
  String get profileAclAllowSession => 'Permitir hasta reiniciar';

  @override
  String get profileEraseExtraFiles =>
      'Si apruebas y reintentas, estos archivos adicionales se eliminarán con el perfil. La eliminación es irreversible.';

  @override
  String get notificationPermissionPolicy =>
      'La política del sistema bloquea las notificaciones de xVeil. Consulta al administrador del dispositivo.';

  @override
  String get notificationPermissionManifest =>
      'Esta instalación no puede enviar notificaciones del sistema.';

  @override
  String get notificationPermissionUnknown =>
      'xVeil no pudo comprobar las notificaciones del sistema. Revisa los ajustes de notificaciones del dispositivo.';

  @override
  String get networkBackgroundPermissionUnknown =>
      'xVeil no pudo comprobar la exención de batería del sistema.';

  @override
  String get networkBackgroundPermissionGranted =>
      'La optimización de batería de Android está desactivada para xVeil.';

  @override
  String get networkBackgroundServiceInactive =>
      'El funcionamiento en segundo plano está activado, pero el servicio o el bloqueo de activación de CPU no están activos. Las transferencias pueden ralentizarse con la pantalla apagada.';

  @override
  String get networkBackgroundSystemRestricted =>
      'Android puede limitar las transferencias en segundo plano (optimización de batería o ahorro de energía).';

  @override
  String get networkBackgroundServiceUnknown =>
      'No se pudo comprobar el estado real del servicio en segundo plano.';

  @override
  String get networkBackgroundServiceChangeFailed =>
      'No se pudo cambiar el estado del servicio en segundo plano. El interruptor muestra tu preferencia.';

  @override
  String get networkBackgroundPreferenceNotSaved =>
      'No se ha podido guardar la opción de ejecución en segundo plano. La próxima vez que se inicie la aplicación, el ajuste puede volver a su valor anterior.';

  @override
  String get networkBackgroundSettingsUnavailable =>
      'Android no pudo abrir los ajustes del sistema de xVeil.';

  @override
  String get exportDirectoryAccessRisk =>
      'Otras cuentas pueden cambiar las entradas de esta carpeta. Es posible que puedan mover o eliminar el archivo exportado.';

  @override
  String downloadDestinationAccessDenied(String path) {
    return 'El sistema denegó el acceso al destino de descarga $path. La descarga está en pausa. Revisa los permisos o elige otro destino.';
  }

  @override
  String sendSourceAccessDenied(String path) {
    return 'El sistema denegó el acceso de lectura a $path.';
  }

  @override
  String get mediaPermissionStatusUnavailable =>
      'La aplicación no pudo determinar si el sistema permite el acceso al micrófono o la cámara.';

  @override
  String get storageAclInheritedFilesAndFolders => 'archivos y carpetas';

  @override
  String get storageAclInheritedFiles => 'archivos';

  @override
  String get storageAclInheritedFolders => 'carpetas';

  @override
  String get storageAclDirectChildrenOnly => 'solo elementos directos';

  @override
  String get trustedDeviceTitle => 'Dispositivo de confianza';

  @override
  String get trustedDeviceDescription =>
      'Renovar automáticamente la credencial del dispositivo de esta identidad sin volver a introducir el secreto de recuperación.';

  @override
  String get trustedDeviceRisk =>
      'El secreto de recuperación se cifrará y la clave quedará en el almacén seguro del sistema de este dispositivo. Quien controle el dispositivo y la identidad desbloqueada podría recuperar la identidad. Actívalo solo en un dispositivo de confianza.';

  @override
  String get trustedDeviceEnable => 'Confiar en este dispositivo';

  @override
  String get trustedDeviceDisable => 'Retirar la confianza';

  @override
  String get trustedDeviceEnabled =>
      'La credencial de este dispositivo se renovará automáticamente.';

  @override
  String get trustedDeviceOff =>
      'Se solicitará el secreto de recuperación cuando sea necesario renovar.';

  @override
  String get trustedDeviceUnavailable =>
      'No se pudo verificar o retirar la confianza guardada. Puedes retirarla o configurarla de nuevo.';

  @override
  String get trustedDeviceSetupFailed =>
      'No se pudo guardar la confianza. Tu identidad sigue disponible; configúrala en Mis dispositivos.';

  @override
  String get trustedDeviceForgetFailed =>
      'No se pudo confirmar la retirada de la clave. La renovación automática está desactivada durante esta sesión. Inténtalo de nuevo en Mis dispositivos.';

  @override
  String get trustedDeviceForgotten =>
      'Se retiró la confianza del dispositivo.';

  @override
  String get trustedDeviceRenewed =>
      'Credencial del dispositivo renovada automáticamente.';

  @override
  String get transferExportSectionsSkipped =>
      'El archivo puede estar incompleto: algunos datos de grupos o de la nube no estaban disponibles o superaban los límites del formato.';

  @override
  String get transferEstimateIncomplete =>
      'No se pudieron contar algunos datos de grupos o de la nube. La estimación es parcial; se intentarán leer de nuevo al exportar.';

  @override
  String get transferEstimateUnknown =>
      'No se ha calculado el tamaño. Aún se puede intentar exportar.';

  @override
  String get transferRetryEstimate => 'Volver a calcular el tamaño';

  @override
  String get recoveryProtectionLabel =>
      'Protección del certificado de recuperación';

  @override
  String get recoveryProtectionCode =>
      'Código aleatorio separado (recomendado)';

  @override
  String get recoveryProtectionPassword => 'Mi propia contraseña';

  @override
  String get recoveryProtectionFile => 'Solo archivo — sin contraseña';

  @override
  String get recoveryPasswordHint =>
      'Usa una contraseña larga y única (al menos 12 caracteres). Argon2id encarece cada intento, pero una contraseña débil aún puede adivinarse sin conexión.';

  @override
  String get recoveryPasswordConfirm => 'Repite la contraseña del certificado';

  @override
  String get recoveryFileOnlyRisk =>
      'Cualquiera que obtenga este archivo puede controlar tu identidad. Guárdalo en un lugar de confianza o almacenamiento cifrado.';

  @override
  String get recoveryFileOnlyAccept =>
      'Entiendo que el archivo por sí solo concede acceso a mi identidad.';

  @override
  String get recoveryReissueWarning =>
      'Reemitir el certificado no revoca las copias anteriores. Un certificado antiguo y su secreto aún recuperan la misma identidad.';

  @override
  String get recoveryApplyProtection => 'Aplicar protección';

  @override
  String get recoveryPasswordLabel => 'Contraseña del certificado';

  @override
  String get recoveryPasswordSaved =>
      'Guarda esta contraseña por separado del certificado. No se puede restablecer.';

  @override
  String get recoveryFileOnlySaved =>
      'Este archivo por sí solo basta para recuperar la identidad.';

  @override
  String get recoveryArchiveFileOnly =>
      'El archivo contiene una credencial de recuperación sin contraseña. Protege el archivo.';

  @override
  String get mediaMusicArtist => 'Artista';

  @override
  String get mediaMusicAlbum => 'Álbum';

  @override
  String get mediaMusicGenre => 'Género';

  @override
  String get mediaMusicIndexTags => 'Leer etiquetas de la música disponible';

  @override
  String get mediaMusicAllTracks => 'Todas las pistas';

  @override
  String mediaMusicTagged(int tagged, int total) {
    return 'Etiquetas: $tagged de $total pistas. Solo se leyeron los archivos disponibles en este dispositivo.';
  }

  @override
  String get mediaMusicTagLimit =>
      'El índice de etiquetas está lleno. La reproducción y las listas siguen disponibles.';

  @override
  String get mediaMinimizeMusic => 'Minimizar reproductor';

  @override
  String get mediaExpandMusic => 'Abrir reproductor';

  @override
  String get mediaCloseMusic => 'Detener y cerrar reproductor';

  @override
  String get mediaPause => 'Pausa';

  @override
  String get mediaEmbeddedSubtitles => 'Subtítulos integrados';

  @override
  String get mediaBackgroundMusic => 'Continuar la música en segundo plano';

  @override
  String get mediaBackgroundMusicBody =>
      'Si el sistema lo permite, la música sigue al minimizar la aplicación o apagar la pantalla. Bloquear o cambiar la identidad de xVeil siempre la detiene.';

  @override
  String get rendezvousTitle => 'Nombre de red y clave del punto de encuentro';

  @override
  String get rendezvousName => 'Nombre de red';

  @override
  String get rendezvousNameHint => 'Vacío: red de esta compilación.';

  @override
  String get rendezvousKey => 'Clave del punto de encuentro';

  @override
  String get rendezvousKeyHint => 'Vacía: punto común de este nombre.';

  @override
  String get rendezvousKeyEmpty => 'Clave: vacía';

  @override
  String get rendezvousKeySet => 'Clave: configurada';

  @override
  String get rendezvousExplain =>
      'El nombre y la clave opcional seleccionan puntos de encuentro públicos de BitTorrent DHT y Nostr. No autorizan el acceso ni aíslan una red ya conectada. Los nodos conocidos y otros métodos habilitados siguen disponibles.';

  @override
  String get rendezvousInvalidName =>
      'Usa 1–64 letras latinas minúsculas, dígitos o guiones; empieza con una letra, sin guion final. Los nombres reservados deben coincidir con la compilación.';

  @override
  String get rendezvousInvalidKey =>
      'La clave debe ocupar como máximo 256 bytes UTF-8.';

  @override
  String get rendezvousSaveFailed =>
      'No se pudo guardar la configuración del punto de encuentro.';

  @override
  String get rendezvousReadFailed =>
      'No se pudo leer el punto de encuentro guardado. No se activa la búsqueda pública por suposición.';

  @override
  String get identityRestoreAction => 'Restaurar';

  @override
  String get identityRestoreTitle => 'Restaurar esta identidad';

  @override
  String get identityRestoreBody =>
      'Esta identidad tiene un certificado de recuperación pero no tiene material de claves, por lo que su nodo no se inicia en una dirección conocida. Elija el certificado e introduzca su código de recuperación; la identidad volverá con la misma dirección.';

  @override
  String get identityRestoreFailed =>
      'El certificado o su código no abrieron esta identidad.';
}
