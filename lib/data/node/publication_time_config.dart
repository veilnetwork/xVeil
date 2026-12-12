// The standalone CLI builder generates this constant in its private
// source copy because dart build cli cannot forward VM defines to AOT.
const configuredPublicationTime = String.fromEnvironment(
  'XVEIL_PUBLICATION_TIME',
);
